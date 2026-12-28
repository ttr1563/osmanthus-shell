#!/usr/bin/env bash
set -euo pipefail
[[ ${RUNNER_KIND:-} == github-hosted ]]
case "${GITHUB_EVENT_NAME:-}" in
  push|workflow_dispatch) ;;
  pull_request)
    jq -e '.sender.login == .repository.owner.login and .pull_request.author_association == "OWNER" and
      .pull_request.head.repo.full_name == .repository.full_name' "$GITHUB_EVENT_PATH" >/dev/null ;;
  *) exit 1 ;;
esac
arch=$(dpkg --print-architecture)
case "$arch" in
  amd64)
    mirror=https://archive.ubuntu.com/ubuntu
    console=ttyS0
    machine=(qemu-system-x86_64 -machine q35)
    ;;
  arm64)
    mirror=https://ports.ubuntu.com/ubuntu-ports
    console=ttyAMA0
    machine=(qemu-system-aarch64 -machine virt)
    ;;
  *) exit 1 ;;
esac

base=$(mktemp -d)
guest=$base/root
distribution=${1:?guest distribution required}
if [[ $distribution == ubuntu ]]; then
  if ! sudo debootstrap --variant=minbase --components=main,universe \
    --include=systemd-sysv,libpam-systemd,dbus,polkitd,libelf1t64,python3-pexpect,python3-pyotp,util-linux,passwd \
    noble "$guest" "$mirror"; then
    sudo tail -60 "$guest/debootstrap/debootstrap.log"
    exit 1
  fi
else
  bash scripts/ci/guest-root.sh "$guest" "$distribution"
fi
if [[ $distribution == fedora ]]; then
  sudo install -m644 dist/guest/{previous,candidate}.rpm "$guest/"
else
  sudo install -m644 dist/previous/*.deb "$guest/previous.deb"
  sudo install -m644 dist/deb/*.deb "$guest/candidate.deb"
fi
sudo touch "$guest/acceptance-guest"
sudo install -m755 scripts/test-installed-truncate.sh "$guest/truncate-test"
sudo install -m644 scripts/ci/installed.py "$guest/installed.py"
sudo install -m644 scripts/ci/acceptance.service "$guest/etc/systemd/system/acceptance.service"
sudo mkdir -p "$guest/etc/systemd/system/multi-user.target.wants"
sudo ln -s ../acceptance.service "$guest/etc/systemd/system/multi-user.target.wants/acceptance.service"

cd "$base"
if [[ $distribution == ubuntu ]]; then
  url=https://cloud-images.ubuntu.com/noble/current/unpacked
  curl -fsS --retry 3 "$url/SHA256SUMS" -o SHA256SUMS
  for part in vmlinuz initrd; do
    file=noble-server-cloudimg-$arch-$part-generic
    curl -fsS --retry 3 "$url/$file" -o "$file"
    grep -F " *$file" SHA256SUMS | sha256sum -c -
    mv "$file" "$part"
  done
else
  if [[ $distribution == fedora ]]; then
    sudo install -m644 "$guest/boot/vmlinuz-ci" vmlinuz
    sudo install -m644 "$guest/boot/initrd.img-ci" initrd
  else
    sudo install -m644 "$guest"/boot/vmlinuz-*-amd64 vmlinuz
    sudo install -m644 "$guest"/boot/initrd.img-*-amd64 initrd
  fi
fi
if [[ $arch == arm64 ]] && gzip -t vmlinuz 2>/dev/null; then
  gzip -dc vmlinuz > Image
  mv Image vmlinuz
fi
truncate -s 3G guest.img
sudo mkfs.ext4 -q -d "$guest" guest.img
timeout 25m "${machine[@]}" -accel tcg -cpu max -m 2048 -smp 2 \
  -display none -serial stdio -nic none -no-reboot \
  -drive file=guest.img,format=raw,if=virtio -kernel vmlinuz -initrd initrd \
  -append "root=/dev/vda rw console=$console panic=5 quiet systemd.show_status=no lsm=lockdown,capability,landlock,yama,apparmor,bpf" \
  | tr -d '\r' | tee serial.log
grep -Fxq 'OSMANTHUS_ACCEPTANCE_PASS' serial.log
