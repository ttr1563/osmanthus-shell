use std::path::Path;

use data_encoding::BASE32_NOPAD;
use hmac::{Hmac, Mac};
use sha2::Sha256;
use zeroize::Zeroizing;

use crate::audit::{self, AuditRecord};
use crate::config::{self, AuthState, Config};
use crate::state::StateLock;
use crate::{OsmanthusError, Result, auth, totp};

fn verifier(code: &str, config: &Config) -> Hmac<Sha256> {
    let mut mac =
        Hmac::<Sha256>::new_from_slice(code.as_bytes()).expect("HMAC accepts any key size");
    mac.update(b"osmanthus-recovery-v1:");
    mac.update(config.totp_secret_base32.as_bytes());
    mac
}

// Called with the state lock held. Preserve the accepted TOTP counter on rollback.
pub fn replace(root: &Path, next: &Config, state: &AuthState, action: &str) -> Result<()> {
    let previous = config::load_config(root)?;
    let previous_state = config::load_auth_state(root)?;
    let mut record = AuditRecord::new(action)?;
    record.result = Some(0);
    config::replace_authenticator(root, next, state)?;
    if let Err(error) = audit::append(root, &record) {
        config::replace_authenticator(root, &previous, &previous_state).map_err(|rollback| {
            OsmanthusError::InvalidState(format!(
                "authenticator audit failed ({error}); rollback also failed ({rollback})"
            ))
        })?;
        return Err(error);
    }
    Ok(())
}

pub fn issue(root: &Path, otp: &str, now: i64) -> Result<Zeroizing<String>> {
    let current = config::load_config(root)?;
    auth::with_verified_code(root, &current, otp, now, || {
        let mut next = config::load_config(root)?;
        let random = Zeroizing::new(rand::random::<[u8; 20]>());
        let code = Zeroizing::new(BASE32_NOPAD.encode(random.as_slice()));
        next.recovery_verifier = Some(verifier(&code, &next).finalize().into_bytes().into());
        replace(
            root,
            &next,
            &config::load_auth_state(root)?,
            "policy_recovery_code_issued",
        )?;
        Ok(code)
    })
}

fn checked_config(root: &Path, code: &str, now: i64) -> Result<(Config, AuthState)> {
    let config = config::load_config(root)?;
    let state = auth::unlocked_state(root, now)?;
    if code.len() == 32
        && config
            .recovery_verifier
            .is_some_and(|digest| verifier(code, &config).verify_slice(&digest).is_ok())
    {
        return Ok((config, state));
    }
    denied(root, &config, state, now)
}

fn denied<T>(root: &Path, config: &Config, state: AuthState, now: i64) -> Result<T> {
    let result = auth::reject(root, config, state, now);
    audit::append(root, &AuditRecord::new("policy_recovery_denied")?)?;
    result
}

pub fn recover(
    root: &Path,
    code: &str,
    now: i64,
    enroll: impl FnOnce(&Config) -> Result<(Zeroizing<String>, i64)>,
) -> Result<()> {
    let (current, _) = {
        let _lock = StateLock::acquire(root)?;
        checked_config(root, code, now)?
    };
    let mut next = Config::new(current.issuer.clone(), current.account.clone())?;
    next.approval_ttl_seconds = current.approval_ttl_seconds;
    next.event_ttl_seconds = current.event_ttl_seconds;
    next.max_auth_failures = current.max_auth_failures;
    next.auth_lock_seconds = current.auth_lock_seconds;
    // Do not hold the daemon's authentication lock while the operator scans the QR.
    let (proof, confirmed_at) = enroll(&next)?;
    let _lock = StateLock::acquire(root)?;
    let (current, state) = checked_config(root, code, confirmed_at)?;
    let Some(counter) = totp::verify_code(&next.totp_secret_base32, &proof, confirmed_at)? else {
        return denied(root, &current, state, confirmed_at);
    };
    replace(
        root,
        &next,
        &AuthState {
            last_accepted_counter: Some(counter),
            ..AuthState::default()
        },
        "policy_authenticator_recovered",
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::Barrier;

    const NOW: i64 = 1_800_000_000;

    fn fixture() -> (tempfile::TempDir, Config) {
        let dir = tempfile::tempdir().unwrap();
        let config = Config::new("test".into(), "admin".into()).unwrap();
        config::initialize(dir.path(), &config).unwrap();
        (dir, config)
    }

    fn otp(config: &Config, now: i64) -> String {
        totp::code_at(&config.totp_secret_base32, now).unwrap()
    }

    fn proof(next: &Config) -> Result<(Zeroizing<String>, i64)> {
        Ok((Zeroizing::new(otp(next, NOW + 60)), NOW + 60))
    }

    #[test]
    fn reissue_recovery_and_replay() {
        let (dir, old) = fixture();
        let root = dir.path();
        assert!(issue(root, "wrong", NOW).is_err());
        let first = issue(root, &otp(&old, NOW), NOW).unwrap();
        assert!(issue(root, &otp(&old, NOW), NOW).is_err());
        let code = issue(root, &otp(&old, NOW + 30), NOW + 30).unwrap();
        assert!(recover(root, &first, NOW + 60, |_| panic!("obsolete code")).is_err());
        assert!(
            recover(root, &code, NOW + 60, |_| Ok((
                Zeroizing::new("bad".into()),
                NOW + 60
            )))
            .is_err()
        );
        assert_eq!(
            config::load_config(root).unwrap().totp_secret_base32,
            old.totp_secret_base32
        );
        recover(root, &code, NOW + 60, proof).unwrap();
        let current = config::load_config(root).unwrap();
        assert_ne!(current.totp_secret_base32, old.totp_secret_base32);
        assert!(current.recovery_verifier.is_none());
        assert!(recover(root, &code, NOW + 60, |_| panic!("reused")).is_err());
        assert!(
            auth::with_verified_code(root, &old, &otp(&old, NOW + 90), NOW + 90, || Ok(()))
                .is_err()
        );
        assert!(issue(root, &otp(&current, NOW + 60), NOW + 60).is_err());
        issue(root, &otp(&current, NOW + 90), NOW + 90).unwrap();
        for file in [
            config::CONFIG_FILE,
            config::AUDIT_FILE,
            config::AUTH_STATE_FILE,
        ] {
            let contents = fs::read_to_string(root.join(file)).unwrap();
            assert!(!contents.contains(code.as_str()) && !contents.contains(first.as_str()));
        }
    }

    #[test]
    fn failed_audit_preserves_previous_enrollment_and_recovery() {
        let (dir, old) = fixture();
        let root = dir.path();
        let code = issue(root, &otp(&old, NOW), NOW).unwrap();
        let log = root.join(config::AUDIT_FILE);
        let backup = root.join("backup");
        fs::rename(&log, &backup).unwrap();
        assert!(recover(root, &code, NOW + 60, proof).is_err());
        assert_eq!(
            config::load_config(root).unwrap().totp_secret_base32,
            old.totp_secret_base32
        );
        fs::rename(backup, log).unwrap();
        recover(root, &code, NOW + 60, proof).unwrap();
    }

    #[test]
    fn parallel_recovery_only_commits_once() {
        let (dir, old) = fixture();
        let root = dir.path();
        let code = issue(root, &otp(&old, NOW), NOW).unwrap();
        let barrier = Barrier::new(2);
        let attempt = || {
            recover(root, &code, NOW + 60, |next| {
                barrier.wait();
                proof(next)
            })
            .is_ok()
        };
        std::thread::scope(|scope| {
            let other = scope.spawn(attempt);
            assert_ne!(attempt(), other.join().unwrap());
        });
    }

    #[test]
    fn expired_lockout_resets_enrollment_attempts() {
        let (dir, old) = fixture();
        let root = dir.path();
        let code = issue(root, &otp(&old, NOW), NOW).unwrap();
        for _ in 0..old.max_auth_failures {
            assert!(recover(root, "wrong", NOW, proof).is_err());
        }
        let now = NOW + old.auth_lock_seconds;
        assert!(matches!(
            recover(root, &code, now, |_| Ok((
                Zeroizing::new("invalid".into()),
                now
            ))),
            Err(OsmanthusError::InvalidCode)
        ));
        let state = config::load_auth_state(root).unwrap();
        assert_eq!(state.failed_attempts, 1);
        assert_eq!(state.locked_until_unix, None);
        recover(root, &code, now, proof).unwrap();
    }

    #[test]
    fn recovery_obeys_lockout_and_rotation() {
        let (dir, old) = fixture();
        let root = dir.path();
        let code = issue(root, &otp(&old, NOW), NOW).unwrap();
        for _ in 0..old.max_auth_failures {
            assert!(matches!(
                recover(root, "wrong", NOW, proof),
                Err(OsmanthusError::InvalidCode)
            ));
        }
        assert!(matches!(
            recover(root, &code, NOW, proof),
            Err(OsmanthusError::AuthenticationLocked(_))
        ));
        let next = Config::new("test".into(), "admin".into()).unwrap();
        replace(
            root,
            &next,
            &AuthState::default(),
            "policy_authenticator_rotated",
        )
        .unwrap();
        assert!(recover(root, &code, NOW + 60, |_| panic!("rotated")).is_err());
    }
}
