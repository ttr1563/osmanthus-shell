# Changelog

All notable changes are documented in this file. Versions follow Semantic
Versioning after the initial `0.1.0` release.

## [0.2.0-rc.6] - 2026-12-29

- Clarify which files Osmanthus protects on the English and Japanese home pages.

## [0.2.0-rc.5] - 2026-12-29

- Compare protected and unprotected deletes in the English and Japanese
  guides. Follow the installation walkthrough to test a temporary file.

## [0.2.0-rc.4] - 2026-12-28

- Clarify that AWS Session Manager is optional. The standard Linux setup
  no longer asks operators to copy the SSM session template.

## [0.2.0-rc.3] - 2026-12-28

- Issue a single-use recovery code before losing access to the administrator
  authenticator. Confirm a replacement device without changing policy.
- Allow the local Polkit account to query service decisions. Administrative
  operations still require root and authentication.
- Select the matching inode_setattr hook from kernel BTF for truncate protection.
- Add installed-package tests for Ubuntu, Debian and Fedora, and publish a
  sitemap for the English and Japanese guides.

## [0.2.0-rc.2] - 2026-12-01

### Changed

- simplify the English and Japanese GitHub Pages copy around product value,
  operation, installation, and the current security boundary;
- keep platform roadmaps and release-engineering status in the repository
  documentation instead of the public site copy.

## [0.2.0-rc.1] - 2026-11-30

### Added

- Linux BPF LSM enforcement for selected delete, rename, truncate, write,
  ownership, mode, hard-link, and mount-boundary operations below protected
  roots;
- a privileged daemon with pinned enforcement, local JSONL evidence, monitored
  exec and optional PTY sessions, and authenticated policy reload;
- TOTP-authenticated maintenance scoped by path, operation, duration, and caller
  cgroup;
- named systemd service start/stop protection through Polkit, with an explicit
  authenticated service-control path;
- native x86-64 and ARM64 package builders, signed-repository tooling, and
  lifecycle checks for deb and RPM packages.

### Changed

- rename the enforced Linux product and commands to `osmanthus`, `osmanthusd`,
  and `osmanthus-shell`;
- move new system policy, daemon runtime, audit, and BPF pin paths into the
  `osmanthus` namespace;
- refuse startup or package installation while pre-release Onyx BPF pins or an
  Onyx supervised login shell remain.

### Migration

- public Onyx v0.1.3 artifacts and release notes remain historical and are not
  rewritten;
- Onyx user state and system policy are not imported automatically because the
  public wrapper and the enforced Osmanthus architecture have different trust
  boundaries;
- `v0.2.0-rc.1` is a source and documentation candidate; package and repository
  publication remain subject to the documented clean-host and signing gates.

## Legacy Onyx releases

## [0.1.3] - 2026-10-08

### Changed

- compact terminal enrollment QR output from 114 columns by 57 rows to 41 columns by 21 rows for a representative production label;
- render QR modules with Unicode half blocks and place the QR last so the complete code remains visible in a 24-line terminal;
- omit optional `algorithm`, `digits`, and `period` provisioning parameters when they equal the RFC 6238 and authenticator defaults.

### Compatibility

- TOTP remains SHA-1, six digits, and a 30-second period;
- state schema, system policy, approval behavior, audit records, and package installation paths are unchanged.

## [0.1.2] - 2026-10-08

### Added

- signed `amd64` APT repository packaging for Debian 12 and Ubuntu 22.04 or later;
- immutable release-tag installation with Cargo;
- English and Japanese installation guides covering DNF, APT, Homebrew, source, and Windows x64 through WSL 2;
- APT signing, verification, compatibility, rollback, and key-lifecycle runbook.
- root-owned system policy with a separate administrator TOTP for authenticated rule addition and removal;
- fail-closed policy ownership, mode, symlink, schema, size, and SHA-256 consistency checks.

### Distribution boundary

- WSL support covers only Linux commands inside WSL that pass through `onyx run`;
- PowerShell, Command Prompt, native Windows processes, and native macOS command protection remain unsupported;
- uninstalling a Debian package does not delete user execution state, system policy, administrator authentication state, or audit evidence.

## [0.1.1] - 2026-10-08

### Added

- signed Amazon Linux 2023 `x86_64` RPM and DNF repository packaging;
- `onyx-release` bootstrap package with repository configuration and public signing key;
- English and Japanese GitHub Pages with language metadata and navigation;
- package signing, publication, key rotation, and rollback runbook.

### Distribution boundary

- the initial RPM repository supports Amazon Linux 2023 on `x86_64` only;
- uninstalling the RPM does not delete Onyx state or audit evidence.

## [0.1.0] - 2026-10-08

### Added

- explicit `onyx run -- <command>` protection for Linux commands;
- built-in high-risk command rules and additive site-specific policy rules;
- RFC 6238 TOTP enrollment and approval with replay and rate-limit protection;
- short-lived, command-bound permits that are consumed before process creation;
- local redacted JSONL audit records and a root-owned logrotate example;
- owner/mode, symlink, regular-file, size-bound, atomic-write, and state-lock checks;
- CLI status, audit inspection, and non-executing policy checks;
- security model, architecture, operations runbook, and GitHub Pages documentation;
- Homebrew Formula for source installation on Linux and macOS.

### Security boundary

- v0.1 protects only commands launched through `onyx run`;
- TOTP state is readable by its owning operating-system identity and is not a boundary against that identity or root;
- local-only audit records are not tamper-proof against privileged access.

[0.1.3]: https://github.com/ttr1563/onyx/releases/tag/v0.1.3
[0.1.2]: https://github.com/ttr1563/onyx/releases/tag/v0.1.2
[0.1.1]: https://github.com/ttr1563/onyx/releases/tag/v0.1.1
[0.1.0]: https://github.com/ttr1563/onyx/releases/tag/v0.1.0
