# Osmanthus

Osmanthus is a pre-release Linux server guard that blocks configured destructive
filesystem operations below protected directories and mediates direct runtime
operations for selected systemd services. Normal commands do not need an
`osmanthus run` prefix. A privileged daemon keeps the policy boundary active,
writes local JSONL evidence, and grants scoped maintenance after TOTP
authentication.

> [!IMPORTANT]
> Osmanthus does not have a stable package release yet. Historical Onyx packages
> are a different, explicit-wrapper product and do not provide this enforcement
> backend. Evaluate Osmanthus from a reviewed commit only; do not treat a mutable
> branch or an old Onyx artifact as a production release.

## What it does

- Denies delete, rename/move (including exchange), open-time and direct truncate,
  opt-in non-truncating writes,
  ownership changes, and mode changes
  below administrator-selected roots using Linux BPF LSM hooks.
- Applies the filesystem boundary host-wide, including alternate interpreters,
  scheduled jobs, and services.
- Records kernel denials and `execve`/`execveat` events for enrolled UIDs in
  `/var/log/osmanthus/audit.jsonl`.
- Can supervise an enrolled interactive shell through a PTY and record its
  input/output without changing command syntax.
- Allows a root administrator with the policy TOTP to create a maintenance
  lease for one path, selected operation classes, duration, and caller cgroup.
- Keeps BPF enforcement pinned if `osmanthusd` crashes or restarts. Maintenance
  leases are memory-only and disappear on restart.
- Rejects hard links into or out of a protected tree and refuses to enroll a
  tree that already contains hard-linked non-directory entries.
- Denies direct start, stop, kill, and restart requests for selected systemd
  services through Polkit. An administrator uses the TOTP-authenticated
  `osmanthus service` path when the operation is intentional.

Osmanthus does not protect a host after root, the kernel, or the boot trust chain is
compromised. It does not hide policy values: integrity comes from root ownership,
read-only files, a SHA-256 companion digest, and authenticated CLI mutations.
Secrets must never be stored in rule values.

## Architecture

```text
normal shell / service / script
        │
        ├── execve events for enrolled UID ───────┐
        │                                         │
        └── destructive filesystem syscall        │
                         │                        │
                  Linux BPF LSM                   │
                  │            │                  │
            unprotected      protected            │
              allow       deny before change      │
                               │                  │
                               └──── ring buffer ──┤
                                                  ▼
                                             root osmanthusd
                                                  │
                                  /var/log/osmanthus/audit.jsonl

systemctl / systemd D-Bus
        │
        └── Polkit rule ── osmanthus-polkit ── active daemon policy
                                    │
                              allow host policy
                               or deny + audit
```

The final decision is `protected root × operation class`; executable names and
shell strings are not the enforcement boundary. Thus Python, Node.js, or a
renamed binary cannot bypass a protected delete by avoiding the `rm` name.

See [architecture](docs/architecture.md), the authoritative
[enforcement requirements](docs/enforcement-requirements.md), the
[operations runbook](docs/operations.md), and the dedicated
[AWS SSM entry-point procedure](docs/ssm.md).

## Build from source

The current enforced backend targets native Linux x86-64 and ARM64 builds with a
kernel that enables BPF LSM and the `bpf_loop` helper. systemd and Polkit are
required for named-service mediation. Building requires Rust, clang/LLVM,
libelf, zlib, and libbpf headers; the produced binaries embed the BPF object and
do not require clang at runtime.

```bash
git clone https://github.com/ttr1563/osmanthus-shell.git
cd osmanthus-shell
git checkout <reviewed-commit>
cargo build --release --locked
sudo install -m 0755 target/release/osmanthus /usr/bin/osmanthus
sudo install -m 0755 target/release/osmanthusd /usr/bin/osmanthusd
sudo install -m 0755 target/release/osmanthus-shell /usr/bin/osmanthus-shell
sudo install -D -m 0755 target/release/osmanthus-polkit /usr/libexec/osmanthus-polkit
sudo install -m 0644 ops/systemd/osmanthusd.service /usr/lib/systemd/system/osmanthusd.service
sudo install -D -m 0644 ops/polkit/00-osmanthus.rules /usr/share/polkit-1/rules.d/00-osmanthus.rules
sudo install -m 0644 ops/logrotate/osmanthus /etc/logrotate.d/osmanthus
sudo install -D -m 0644 ops/ssm/osmanthus-session.json /usr/share/osmanthus/ssm/osmanthus-session.json
```

RPM and deb build scripts are available for release engineering:

```bash
VERSION="$(awk -F '"' '/^version = "/ { print $2; exit }' Cargo.toml)"
scripts/build-rpm.sh "$VERSION" dist/rpm
scripts/build-deb.sh "$VERSION" dist/deb
scripts/test-rpm.sh "$VERSION" "dist/rpm/$(rpm --eval '%{_target_cpu}')"
scripts/test-deb.sh "$VERSION" dist/deb
scripts/package-source.sh "$VERSION" "dist/osmanthus-$VERSION.tar.gz"
scripts/test-source-package.sh "$VERSION"
```

The local tests inspect the package payload and CLI without requiring a public
repository. They do not replace a clean-host install, daemon, login-shell,
upgrade, or uninstall test. The public DNF/APT repositories are not updated by
these commands. Binary package builders require a committed, clean worktree at
both the start of the build and immediately before artifact placement; this
prevents reviewed source archives and binaries from representing different
inputs. They also refuse to replace an existing same-version artifact; publish a
new version instead. The source archive is generated from one fixed committed
`HEAD`, not the working tree, and also refuses to replace an existing artifact.
Its test requires two byte-identical builds while excluding historical package
repositories, build output, and the legacy Homebrew formula.
The deb builder maps native Linux `x86_64` to Debian `amd64` and `aarch64` to
`arm64`. The deb and RPM builders deliberately reject cross-packaging and
unsupported hosts. The current ABI and service-control package still require
native ARM64 clean-host revalidation; prior ARM64 results do not accept the
current revision. Each advertised distribution and architecture requires its
own installed-package integration result.
The retained Homebrew formula is historical Onyx packaging, not an Osmanthus
installation path.
Release engineering for the future signed repositories is documented in the
[Osmanthus APT runbook](docs/osmanthus-apt-repository.md) and
[Osmanthus RPM runbook](docs/osmanthus-rpm-repository.md). Release candidates
do not enter the stable package channels.

### Migrating from Onyx

Do not run the pre-release Onyx and Osmanthus kernel backends together. Before
installing Osmanthus, restore every account whose login shell is
`/usr/bin/onyx-shell` and use the matching Onyx binary to decommission any
`/sys/fs/bpf/onyx` pins. The Osmanthus daemon and package pre-install checks
refuse to continue while either remains.

Legacy Onyx state below `~/.local/state/onyx`, `/var/lib/onyx`, or `/etc/onyx`
is retained for audit and rollback but is not imported. Initialize the new
root-owned Osmanthus policy explicitly after installation. See the
[legacy compatibility inventory](docs/legacy-onyx.md) before removing old
artifacts or repository configuration.

## Initial setup

Initialize the root-owned policy and enroll its administrator TOTP:

```bash
sudo osmanthus policy init --account production-policy-admin
sudo systemctl daemon-reload
sudo systemctl enable --now osmanthusd
osmanthus daemon status
```

The QR/URI is displayed only during initialization. Enroll a separately
controlled primary and recovery authenticator, or retain the enrollment secret
in an approved offline store. Rotate it while the current authenticator is
available with `sudo osmanthus policy auth rotate`; the previous secret is
invalid immediately. This pre-release does not yet provide an accepted
lost-authenticator recovery flow.

Add a real directory and the destructive actions to protect:

```bash
sudo osmanthus policy protect add --path /srv/production \
  --action delete \
  --action rename \
  --action truncate \
  --action change-permissions
```

Add `--action write` only where ordinary writes must also be denied. It covers
write syscalls and new writable shared mappings, so enabling it on an application
data directory will also stop legitimate application writes until maintenance
is granted.

Each policy mutation requires root and the policy-administrator TOTP. The CLI
writes a validated replacement and asks the daemon to reload it. If daemon
reload or audit fails, it restores the previous policy.
Protected roots must not contain hard-linked non-directory entries. Osmanthus
checks this recursively during activation and keeps hard-link topology changes
blocked even during maintenance, because an external alias would outlive a
temporary lease.

Enroll a non-root UID for process evidence and select its real shell:

```bash
sudo osmanthus policy monitor add 1001 --shell /bin/bash
sudo osmanthus policy list
```

When `--shell` is present, Osmanthus verifies that it is the account's current shell,
stores it for rollback, and changes the account to `/usr/bin/osmanthus-shell`. Removing
the monitored UID restores the recorded real shell. Removing the final managed
login shell also removes the Osmanthus entry from `/etc/shells`. Omitting
`--shell` enrolls exec evidence only and does not change the login account.

AWS SSM does not necessarily enter through the account login shell. Use the
custom Session document and IAM restrictions in [docs/ssm.md](docs/ssm.md) to
obtain PTY evidence for SSM sessions. The protected-root kernel boundary remains
active even when a remote entry point is not enrolled for transcript capture.

## Normal operation

No wrapper is needed for filesystem enforcement:

```bash
rm -rf /srv/production/releases/old
# rm: cannot remove ...: Operation not permitted
```

The process can start, but the protected resource operation is denied before
the target changes. Destructive work outside configured roots remains usable.

Protect a canonical systemd service and require TOTP for its direct runtime
control:

```bash
sudo osmanthus policy service add --unit postgresql.service --action stop
systemctl restart postgresql.service   # denied for a non-root caller
sudo osmanthus service restart postgresql.service
```

`restart`, `try-restart`, `reload-or-restart`, and `kill` are treated as
stop-capable operations. Add `--action start` when service activation must also
require TOTP. Osmanthus does not mediate root: do not grant operators arbitrary
`sudo systemctl` access if this boundary is required. systemd 249-255 does not
provide per-unit Polkit details for enable, disable, or mask, so those unit-file
operations and indirect dependency/isolate stops are not claimed as protected.

`osmanthus check -- ...` and `osmanthus run -- ...` remain compatibility and diagnostic
commands. They are not required by, and do not prove, kernel enforcement.

## Temporary maintenance

The default is five minutes and the initial maximum is thirty minutes. Both are
shown by `policy list`; change them, up to the hard 24-hour limit, through the
authenticated policy command:

```bash
sudo osmanthus policy maintenance set --default 15m --maximum 12h
```

Grant only the required path and operation classes:

```bash
sudo osmanthus maintenance grant \
  --path /srv/production/releases/old \
  --action delete \
  --for 5m

sudo osmanthus maintenance list
sudo osmanthus maintenance revoke LEASE_ID
```

For a long data migration, pause every configured action below one protected
path without unloading enforcement:

```bash
sudo osmanthus maintenance pause --path /srv/production/database --for 8h
```

A lease never disables logging, is lost when the daemon restarts, and cannot
authorize another path or action class. `maintenance pause` is still scoped to
one protected path and the cgroup from which the authenticated request was
made; another SSH/login cgroup remains blocked. Every process already sharing
that cgroup receives the lease. For SSM or another entry point that may share a
service cgroup, first enter a dedicated transient systemd service as described
in [the operations runbook](docs/operations.md).
Hard-link creation across a protected boundary is not an operation class and is
never enabled by a maintenance lease.

## Local evidence

The enforced daemon writes kernel, process, lease, and session records as JSONL
to `/var/log/osmanthus/audit.jsonl`. Authenticated policy and authenticator
administration is recorded separately in `/etc/osmanthus/admin/audit.jsonl`.
The default logrotate policy rotates both root-only records locally.
Shipping to S3, CloudWatch, a SIEM, or another service is intentionally external
to Osmanthus.

The packaged systemd sandbox keeps policy files read-only. Its only writable
exception below `/etc/osmanthus` is `/etc/osmanthus/admin`, where the daemon
atomically updates TOTP replay-prevention and lockout state.

## Data and database protection

Filesystem protection alone does not prevent credential theft or data
exfiltration. Keep database files, credential files, database connections, and
general outbound traffic as separate policy boundaries. The current release
implements filesystem integrity; read restrictions and destination-aware
network controls are designed but not yet advertised as enforced features. See
[data protection](docs/data-protection.md).

## Current Linux release gates

This pre-release revision is not ready for a production release until all of the
following are completed and tested from packages:

- clean-host Debian/Ubuntu amd64 install, upgrade, rollback, and uninstall;
- current-ABI Ubuntu 24.04 arm64 enforcement and lifecycle revalidation;
- an AWS SSM custom-document entry-point test;
- a documented break-glass restore test for a lost policy-administrator authenticator;
- packaged verification of opt-in non-truncating writes and long maintenance on
  every advertised architecture;
- packaged Polkit/D-Bus verification for protected and unrelated systemd services;
- install and rollback from public, dedicated Osmanthus RPM and deb signing
  identities and repository metadata.

Amazon Linux 2023 x86-64 package install, kernel enforcement, scoped
maintenance, audit failure behavior, monitored PTY sessions, same-ABI upgrade
and rollback, authenticated decommission, and uninstall have passed on kernel
6.1. Local repository generation and signature verification have also passed
with an ephemeral test identity; that does not prove the future public signing
identity or clean-host repository bootstrap. Ubuntu 24.04 arm64 passed the prior
ABI lifecycle, but the current ABI 5 descriptor-truncate fix still requires its
native kernel 6.8 revalidation. These results must not be generalized to an
untested distribution, architecture, entry point, or signing identity.

The `v0.2.0-rc.2` source and documentation candidate does not publish packages
or enter the stable APT/DNF channels. Signed repository publication follows
clean-host candidate acceptance and its observation period.

These gates apply to the Linux release. A native Windows Server service/backend
and Windows Server tests are a separate platform track; Windows support is not
advertised until they pass. macOS native enforcement is deferred. WSL is Linux
enforcement and is not a substitute for Windows Server support. The separate
[Windows Server native track](docs/windows-server.md) defines its driver,
service, packaging, test-environment, and acceptance boundaries without making
a current support claim.

## Development checks

The Linux verification workflow runs Rust and packaging regression checks on
code-related pull requests. Push a matching `vX.Y.Z-rc.N` tag or select
**Actions → Linux verification → Run workflow** on `main` or `develop` for
the full suite. Other manual refs run regression checks only.
For pre-merge acceptance, the repository owner can include `[linux-e2e]`
in the title of a same-repository PR. Remove the marker before pushing changes
that only need regression checks. RPM tests use a Fedora container.

The two standard public Ubuntu runners run sequentially. Each inspects native
deb and RPM packages and boots an offline Ubuntu 24.04 QEMU guest for deb
installation, upgrade and rollback against the pinned same-ABI rc.1 baseline,
enforcement, TOTP maintenance, Polkit, audit and removal checks. Update the
baseline in `scripts/ci/ubuntu-guest.sh` when changing the supported upgrade
path. A missing kernel capability or missing guest success marker fails the job.
Record the kernel version from the log. RPM host lifecycle, AWS SSM, public
repository bootstrap and authenticator recovery require separate acceptance.

```bash
cargo fmt --all -- --check
cargo test --locked --all-targets --all-features
cargo clippy --locked --all-targets --all-features -- -D warnings
scripts/test-public-docs.sh
test ! -e /sys/fs/bpf/osmanthus
sudo ./target/debug/examples/bpf-smoke
```

The transient BPF smoke test uses a temporary directory under `/var/tmp` and
refuses to run while a packaged or persistent Osmanthus backend is attached. Do
not stop the daemon and remove pins by hand to satisfy this precondition. Use the
installed-package acceptance helper below on an enrolled host.

The separate persistence smoke test replaces pinned programs, simulates an
incompatible ABI, and decommissions its test backend. Run it only on a disposable
host with no existing Osmanthus pins, using an existing canonical empty root:

```bash
sudo install -d -m 0700 /var/tmp/osmanthus-persistence-smoke
sudo ./target/debug/examples/bpf-persistence-smoke \
  --acknowledge-disposable-host /var/tmp/osmanthus-persistence-smoke
```

For installed-package acceptance, first register a dedicated disposable root with
only the `truncate` action, then exercise the daemon-loaded policy rather than the
transient smoke backend:

```bash
sudo install -d -o "$(id -u)" -g "$(id -g)" -m 0755 \
  /var/tmp/osmanthus-truncate-acceptance
sudo osmanthus policy protect add \
  --path /var/tmp/osmanthus-truncate-acceptance --action truncate
scripts/test-installed-truncate.sh \
  --root /var/tmp/osmanthus-truncate-acceptance \
  --acknowledge-disposable-root
```

The script requires the root to be an existing canonical directory and refuses
`/`. The disposable root must be writable by the identity running the test.
Before changing the root, the script verifies the installed root-owned CLI and
requires every protected root covering the target to enable only `truncate`.
It creates and removes only a uniquely named child, verifies that
`truncate(2)`, descriptor-based `ftruncate(2)`, and `O_TRUNC` preserve the target,
and verifies that a non-truncating write remains available under a truncate-only
policy. Run it only in a disposable VM or a reviewed test root; policy removal and
authenticated daemon decommission remain explicit operator steps.

## License

[MIT](LICENSE)
