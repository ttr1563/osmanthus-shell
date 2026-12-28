# Operations runbook

This runbook describes the enforced Linux branch. It is not a production
release procedure until every gate in the README is closed.

## Prerequisites

- Native Linux x86-64 or ARM64 with BTF, BPF LSM enabled and active, and the
  `bpf_loop` helper. Each architecture must pass its own package integration
  gate before release.
- systemd, Polkit, and a mounted bpffs at `/sys/fs/bpf`.
- root access for installation and policy changes.
- a separate RFC 6238 authenticator controlled by the policy administrator.
- a tested console/recovery path before changing any login entry point.

Confirm the kernel capabilities before installation:

```bash
test -r /sys/kernel/btf/vmlinux
grep -qw bpf /sys/kernel/security/lsm
mountpoint /sys/fs/bpf
sudo bpftool feature probe kernel | grep -A200 'program type lsm' | grep -w bpf_loop
```

## Bootstrap

```bash
sudo osmanthus policy init --account production-policy-admin
sudo systemctl enable --now osmanthusd
osmanthus daemon status
```

The packaged service keeps the policy files read-only while allowing only
`/etc/osmanthus/admin` inside that tree to be written by the daemon. This is
required for TOTP replay prevention and lockout state. Do not broaden the
systemd `ReadWritePaths` entry to all of `/etc/osmanthus`.

Use a private console without session recording. While the authenticator works,
run `sudo osmanthus policy auth recovery-code` and enter the current TOTP.
Store the single-use code offline. It appears once. Reissuing it cancels the
previous code.

If you lose the device, run `sudo osmanthus policy auth recover`, enter the
recovery code and scan the new QR. Confirm with the new app's TOTP. The
policy stays in place. Successful recovery invalidates the old enrollment
and consumes the code. Issue another code with the next TOTP.

For a planned change, use `sudo osmanthus policy auth rotate` with the current
TOTP. Rotation also invalidates the recovery code. If both credentials are
lost, there is no unauthenticated reset.

Add one existing canonical directory at a time:

```bash
sudo osmanthus policy protect add --path /srv/application \
  --action delete --action rename --action truncate \
  --action change-permissions
```

Use `--action write` only when ordinary application writes must be stopped too.
This is suitable for immutable release or credential directories, but normally
not for a live database data directory.

Before enrollment, remove or redesign hard-linked non-directory entries below
the selected root. Osmanthus rejects such a root and always blocks creation of
hard links into or out of an active protected tree. Maintenance does not relax
this topology rule.

## Protected systemd services

Register the canonical `.service` unit and the direct runtime operations that
require TOTP:

```bash
sudo osmanthus policy service add \
  --unit postgresql.service \
  --action stop

systemctl restart postgresql.service   # expected: denied for non-root
sudo osmanthus service restart postgresql.service
systemctl status postgresql.service
```

Protect `start` separately when activation also needs approval. Stop protection
also covers kill and restart variants. The authenticated command submits a
non-blocking systemd job; verify its final state explicitly. Direct denials,
authorization, accepted requests, and failures are written to the daemon JSONL.

Do not grant the protected operator unrestricted `sudo systemctl`, D-Bus, or
write access to the policy, Polkit rule, helper, daemon, or unit files. Root is
outside the threat boundary. Per-unit enable/disable/mask and stops caused
indirectly by another dependency or isolate transaction are not protected on
the supported systemd versions. Keep those operations in separate root-only
deployment controls.

Verify both sides of the boundary with disposable files. Never select `/`, a
symlink, or an untested production root for the first check.

```bash
mkdir -p /srv/application/osmanthus-check /tmp/osmanthus-check
touch /srv/application/osmanthus-check/blocked /tmp/osmanthus-check/allowed
rm /srv/application/osmanthus-check/blocked   # expected: denied
rm /tmp/osmanthus-check/allowed               # expected: allowed
test -e /srv/application/osmanthus-check/blocked
```

Current-ABI package acceptance must also verify the descriptor-truncate path on
each advertised architecture. Register a separate disposable root with only the
`truncate` action, then run the source-tree acceptance helper:

```bash
sudo install -d -o "$(id -u)" -g "$(id -g)" -m 0755 \
  /var/tmp/osmanthus-truncate-acceptance
sudo osmanthus policy protect add \
  --path /var/tmp/osmanthus-truncate-acceptance --action truncate
scripts/test-installed-truncate.sh \
  --root /var/tmp/osmanthus-truncate-acceptance \
  --acknowledge-disposable-root
```

Run the helper as the owner of the disposable root. Before creating a fixture, it
verifies the root is writable, checks `/usr/bin/osmanthus` ownership and mode,
requires the root-owned system policy, and rejects a target covered by any action
other than `truncate`, including an action inherited from a protected ancestor.
It must then report a pass for path-based `truncate(2)`,
descriptor-based `ftruncate(2)`, and `O_TRUNC` denial with unchanged contents,
and for an allowed non-truncating write. A pass proves only the installed
truncate boundary; it does not replace package install, audit, maintenance,
decommission, or uninstall acceptance. Remove the policy and test root through
the authenticated lifecycle before destroying the disposable VM.

## Status and evidence

```bash
osmanthus daemon status
sudo osmanthus policy list
sudo osmanthus maintenance list
sudo systemctl status osmanthusd
sudo tail -n 50 /var/log/osmanthus/audit.jsonl
sudo find /sys/fs/bpf/osmanthus -maxdepth 1 -printf '%m %u:%g %f\n'
```

Daemon failure is not evidence that protection detached: pinned LSM links stay
active. Conversely, do not infer that shell transcripts are still being written
while the daemon is down. Treat a daemon/audit outage as an incident and restore
the service before normal operator work continues.

## Login shell setup

Registering a real shell changes only the selected non-root account and records
its original shell for rollback. Both the real shell and `osmanthus-shell` must be
root-owned executable files that are not group/world writable:

```bash
getent passwd operator
sudo osmanthus policy monitor add "$(id -u operator)" --shell /bin/bash
```

Keep a tested console/recovery path. `policy monitor remove UID` restores the
recorded shell and refuses to overwrite unexpected concurrent shell changes.
Removing the final managed login shell also removes `/usr/bin/osmanthus-shell`
from `/etc/shells`.

### Optional SSM terminal recording

AWS SSM starts `sh` by default and can bypass the account login shell. Follow
[`docs/ssm.md`](ssm.md) to create a custom Session document that executes
`/usr/bin/osmanthus-shell`, and constrain IAM to that document. Osmanthus does not mutate
AWS documents or IAM policy during package installation.

## Scoped maintenance

Set the normal default and the maximum accepted duration through authenticated
policy mutation. The hard limit is 24 hours:

```bash
sudo osmanthus policy maintenance set --default 15m --maximum 12h
```

Grant the smallest path, operation set, and duration:

```bash
sudo osmanthus maintenance grant \
  --path /srv/application/releases/old \
  --action delete --for 5m
```

Check the lease, perform the task, then revoke it early:

```bash
sudo osmanthus maintenance list
sudo osmanthus maintenance revoke LEASE_ID
```

For a long migration that needs every configured operation below one path, use
a scoped pause. The lease is bound to the cgroup that connects to the daemon;
another login cgroup remains blocked. Because some SSM and service entry points
can share one cgroup, create a dedicated transient systemd service first:

```bash
sudo systemd-run --quiet --pty --wait --collect --same-dir \
  --unit=osmanthus-maintenance-$(date +%s) /bin/bash
# Run these commands inside that root shell.
osmanthus maintenance pause --path /srv/application/database --for 8h
osmanthus maintenance list
# perform the maintenance
osmanthus maintenance revoke LEASE_ID
exit
```

For an already isolated login cgroup, the direct form is also available:

```bash
sudo osmanthus maintenance pause --path /srv/application/database --for 8h
```

A restart clears all leases. A lease does not stop audit collection and does not
authorize other actions or parent/sibling paths. Osmanthus rejects a new lease when
its path is equal to, above, or below an active lease and their operation sets
overlap; revoke the earlier lease or use a non-overlapping operation class.
Every process already in the bound cgroup receives the lease, so do not treat a
shared service cgroup as an individual operator session.
Hard-link creation across a protected boundary remains denied during a lease;
copy the file explicitly within the approved workflow instead.

An already-existing writable shared memory mapping can continue changing its
file after `write` protection is activated. Stop or restart writers before
activating that action, then verify denial with a disposable file. New writes,
new writable shared mappings, and attempts to make a shared mapping writable
are denied after activation.

## Policy change failure

The CLI saves a candidate, requests daemon reload, and records an audit entry.
If reload or audit fails, it restores the prior policy and asks the daemon to
restore the prior map contents. After any reported rollback error, stop changes
and compare:

```bash
sudo sh -c 'printf "%s  %s\n" \
  "$(cat /etc/osmanthus/policy.sha256)" \
  /etc/osmanthus/policy.json | sha256sum -c -'
osmanthus daemon status
sudo osmanthus policy list
```

`policy.sha256` contains the raw hexadecimal digest, not a `sha256sum` manifest;
the command above supplies the filename explicitly. `policy list` independently
loads the same pair, validates ownership, modes, digest, schema, and policy
values, and fails instead of displaying an inconsistent policy.

Do not directly edit `policy.json`, its digest, or pinned maps.

## Logs

`/var/log/osmanthus/audit.jsonl` is the root-only daemon record for kernel,
process, lease, and session events. `/etc/osmanthus/admin/audit.jsonl` separately
records authenticated policy and authenticator administration. The packaged
logrotate rule rotates both locally as root:root mode 0600. Configure any S3,
CloudWatch, SIEM, or backup shipping in a separate root-controlled service and
alert on write/forwarding failures.

PTY records contain base64-encoded raw terminal input and output. They can
therefore contain passwords, tokens, or application output typed or printed in
the session. Limit root access, retention, backups, and forwarding accordingly;
Osmanthus does not redact arbitrary terminal content.

## Upgrade, rollback, and uninstall

Same-schema program upgrades attach and pin a complete replacement link set
before promoting it. Startup repairs an interrupted promotion. Package upgrade
restarts an already-active daemon, which performs this blue-green replacement.
On Debian-family hosts, installing a rollback package also starts an enabled unit
left inactive or failed by the rejected upgrade; a disabled unit remains stopped.

The service-control helper and daemon use one versioned local protocol. During an
upgrade or rollback that changes this protocol, a mismatched helper and daemon
deny mediated service requests until the package transaction restarts the daemon.
If that restart fails, keep the package transaction failed, restore the matching
package, and verify protected and unrelated service behavior before resuming
operator access. Do not remove the Polkit rule as a recovery shortcut.

The daemon checks the pinned BPF ABI before program replacement. If it reports an
incompatible ABI, the old links remain attached. Do not remove individual pins.
Rollback to the previous package, or schedule a maintenance window to restore
managed login shells, authenticate `daemon decommission`, install the new
package, and initialize a fresh attach. Preserve `/etc/osmanthus` and
`/var/log/osmanthus`; an incompatible policy schema requires a separately
documented policy conversion before startup.

Before uninstall, restore every managed login shell, then authenticate an
explicit decommission:

```bash
sudo osmanthus policy monitor remove UID
getent passwd UID
! grep -Fxq /usr/bin/osmanthus-shell /etc/shells
sudo osmanthus daemon decommission
sudo dnf remove osmanthus        # or: sudo apt-get remove osmanthus
```

The package uninstall script refuses while `/sys/fs/bpf/osmanthus` exists or an
account still uses `/usr/bin/osmanthus-shell`. Ordinary `systemctl stop` does not
remove pinned enforcement. After those checks pass, package removal stops and
disables the systemd unit. The `getent` result must show the recorded original
shell, and the exact `grep` check must fail after removal of the final managed
login shell. Audit and policy files are retained for recovery.

## Incident boundary

Osmanthus is designed against bypass by a managed non-root shell or automation UID.
If root, the kernel, or boot trust is suspected compromised, preserve logs,
isolate the host through the surrounding infrastructure, and rebuild from a
trusted image. Local TOTP or file permissions cannot contain root.
