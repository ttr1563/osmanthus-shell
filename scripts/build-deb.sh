#!/usr/bin/env bash
set -euo pipefail
umask 022

version="${1:?usage: scripts/build-deb.sh VERSION [OUTPUT_ROOT]}"
output_root="${2:-dist/deb}"
repository_root="$(git rev-parse --show-toplevel)"
cd "$repository_root"
source scripts/package-version.sh
target_dir="${CARGO_TARGET_DIR:-$repository_root/target}"
if [[ "$target_dir" != /* ]]; then
  target_dir="$repository_root/$target_dir"
fi
output_root="$(realpath -m "$output_root")"
case "$output_root" in
  "$repository_root/docs/apt/pool/main/o/osmanthus" | "$repository_root/dist"/*) ;;
  *)
    echo "output root must be docs/apt/pool/main/o/osmanthus or a path below dist" >&2
    exit 1
    ;;
esac

require_clean_osmanthus_worktree
build_commit="$(git rev-parse --verify HEAD)"
manifest_version="$(git show "$build_commit:Cargo.toml" | awk -F '"' '/^version = "/ { print $2; exit }')"
if [[ "$version" != "$manifest_version" ]]; then
  echo "version $version does not match Cargo.toml $manifest_version" >&2
  exit 1
fi
parse_osmanthus_package_version "$version"
for command in ar awk basename cargo du find gzip install md5sum realpath sort tar uname xargs; do
  command -v "$command" >/dev/null || {
    echo "required command not found: $command" >&2
    exit 1
  }
done
if [[ "$(uname -s)" != "Linux" ]]; then
  echo "the Debian package must be built natively on Linux" >&2
  exit 1
fi
case "$(uname -m)" in
  x86_64) deb_architecture="amd64" ;;
  aarch64) deb_architecture="arm64" ;;
  *)
    echo "unsupported Debian package architecture: $(uname -m)" >&2
    exit 1
    ;;
esac
package="$output_root/osmanthus_${OSMANTHUS_DEB_VERSION}_${deb_architecture}.deb"
require_new_osmanthus_artifact "$package"

temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
package_root="$temporary/package"
mkdir -p \
  "$package_root/etc/logrotate.d" \
  "$package_root/usr/bin" \
  "$package_root/usr/libexec" \
  "$package_root/usr/share/polkit-1/rules.d" \
  "$package_root/usr/share/doc/osmanthus" \
  "$package_root/usr/share/osmanthus/ssm" \
  "$package_root/lib/systemd/system"

cargo build --release --locked
install -m0755 "$target_dir/release/osmanthus" "$package_root/usr/bin/osmanthus"
install -m0755 "$target_dir/release/osmanthusd" "$package_root/usr/bin/osmanthusd"
install -m0755 "$target_dir/release/osmanthus-shell" "$package_root/usr/bin/osmanthus-shell"
install -m0755 "$target_dir/release/osmanthus-polkit" "$package_root/usr/libexec/osmanthus-polkit"
install -m0644 ops/polkit/00-osmanthus.rules \
  "$package_root/usr/share/polkit-1/rules.d/00-osmanthus.rules"
install -m0644 ops/logrotate/osmanthus "$package_root/etc/logrotate.d/osmanthus"
install -m0644 ops/systemd/osmanthusd.service "$package_root/lib/systemd/system/osmanthusd.service"
install -m0644 LICENSE "$package_root/usr/share/doc/osmanthus/copyright"
gzip -9 -n -c README.md > "$package_root/usr/share/doc/osmanthus/README.md.gz"
gzip -9 -n -c docs/operations.md > "$package_root/usr/share/doc/osmanthus/operations.md.gz"
gzip -9 -n -c docs/ssm.md > "$package_root/usr/share/doc/osmanthus/ssm.md.gz"
chmod 0644 "$package_root/usr/share/doc/osmanthus/README.md.gz" \
  "$package_root/usr/share/doc/osmanthus/operations.md.gz" \
  "$package_root/usr/share/doc/osmanthus/ssm.md.gz"
install -m0644 ops/ssm/osmanthus-session.json \
  "$package_root/usr/share/osmanthus/ssm/osmanthus-session.json"

installed_size="$(du -sk --apparent-size "$package_root" | awk '{ print $1 }')"
cat > "$temporary/control" <<EOF
Package: osmanthus
Version: ${OSMANTHUS_DEB_VERSION}
Architecture: $deb_architecture
Maintainer: Osmanthus maintainers <ttr1563@users.noreply.github.com>
Installed-Size: ${installed_size}
Depends: libc6 (>= 2.34), libelf1, libgcc-s1, passwd, polkitd, systemd, zlib1g
Conflicts: onyx
Section: admin
Priority: optional
Homepage: https://ttr1563.github.io/osmanthus-shell/
Description: policy-enforced Linux server guard with local audit evidence
 Osmanthus uses a privileged daemon and Linux BPF LSM hooks to deny configured
 destructive filesystem operations below protected roots. It also requires TOTP
 for selected direct systemd service operations and writes local JSONL evidence.
EOF
printf '/etc/logrotate.d/osmanthus\n' > "$temporary/conffiles"
cat > "$temporary/preinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = install ]; then
  if [ -e /sys/fs/bpf/onyx ]; then
    echo "osmanthus: legacy Onyx BPF pins remain; decommission Onyx before installation" >&2
    exit 1
  fi
  if getent passwd | awk -F: '$7 == "/usr/bin/onyx-shell" { found=1 } END { exit !found }'; then
    echo "osmanthus: restore accounts that still use /usr/bin/onyx-shell before installation" >&2
    exit 1
  fi
fi
exit 0
EOF
cat > "$temporary/postinst" <<'EOF'
#!/bin/sh
set -e
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload >/dev/null 2>&1 || true
  if systemctl is-active --quiet osmanthusd.service; then
    systemctl try-restart osmanthusd.service
  elif systemctl is-enabled --quiet osmanthusd.service; then
    systemctl restart osmanthusd.service
  fi
fi
exit 0
EOF
cat > "$temporary/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = remove ]; then
  if [ -e /sys/fs/bpf/osmanthus ]; then
    echo "osmanthus: run 'sudo osmanthus daemon decommission' before uninstall" >&2
    exit 1
  fi
  if getent passwd | awk -F: '$7 == "/usr/bin/osmanthus-shell" { found=1 } END { exit !found }'; then
    echo "osmanthus: restore monitored login shells before uninstall" >&2
    exit 1
  fi
  if [ -d /run/systemd/system ]; then
    systemctl disable --now osmanthusd.service
  fi
fi
exit 0
EOF
cat > "$temporary/postrm" <<'EOF'
#!/bin/sh
set -e
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload >/dev/null 2>&1 || true
fi
exit 0
EOF
chmod 0755 "$temporary/preinst" "$temporary/postinst" "$temporary/prerm" "$temporary/postrm"
(
  cd "$package_root"
  find . -type f -printf '%P\0' | sort -z | xargs -0 md5sum
) > "$temporary/md5sums"
printf '2.0\n' > "$temporary/debian-binary"

source_date_epoch="${SOURCE_DATE_EPOCH:-0}"
tar \
  --sort=name \
  --owner=0 --group=0 --numeric-owner \
  --mtime="@${source_date_epoch}" \
  -C "$temporary" \
  -czf "$temporary/control.tar.gz" control conffiles md5sums preinst postinst prerm postrm
tar \
  --sort=name \
  --owner=0 --group=0 --numeric-owner \
  --mtime="@${source_date_epoch}" \
  -C "$package_root" \
  -czf "$temporary/data.tar.gz" .

mkdir -p "$output_root"
temporary_package="$temporary/$(basename "$package")"
(
  cd "$temporary"
  ar rcsD "$temporary_package" debian-binary control.tar.gz data.tar.gz
)
test "$(git rev-parse --verify HEAD)" = "$build_commit"
require_clean_osmanthus_worktree
require_new_osmanthus_artifact "$package"
install -m0644 "$temporary_package" "$package"

ar t "$package"
sha256sum "$package"
