# Legacy Onyx compatibility inventory

Onyx v0.1.x is a retired explicit command wrapper. It is not an Osmanthus
package, does not install the Osmanthus daemon or BPF LSM backend, and must not
be used as an Osmanthus release source.

The repository retains the following Onyx material for existing installations,
audit history, rollback, and migration:

- `docs/releases/0.1.*.md`: historical release notes;
- `docs/apt/` and `docs/rpm/`: previously published repository artifacts;
- `docs/apt-repository.md` and `docs/package-repository.md`: historical signing
  and repository runbooks;
- `Formula/onyx.rb`: historical Homebrew formula;
- `packaging/deb/onyx.sources`, `packaging/rpm/onyx.repo`, and
  `packaging/rpm/onyx-release.spec`: historical repository bootstrap sources;
- `/usr/bin/onyx-shell` and `/sys/fs/bpf/onyx` checks in Osmanthus packaging:
  migration guards that prevent both enforcement generations from running
  together.

Do not delete old state or repository configuration until its audit-retention
and rollback value has been reviewed. Before installing Osmanthus, restore any
account that still uses `/usr/bin/onyx-shell` and decommission the matching old
BPF pins with the corresponding Onyx binary. Osmanthus does not import Onyx
policy, authentication state, permits, or audit records.

New documentation, packages, signing identities, and repository metadata use
the Osmanthus name and `https://github.com/ttr1563/osmanthus-shell` namespace.
