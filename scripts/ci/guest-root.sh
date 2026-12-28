#!/usr/bin/env bash
# Prepare a minimal root filesystem in a container, then boot its own kernel in QEMU.
set -euo pipefail
guest=$1
case "$2" in
  debian)
    image=debian@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
    setup='
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y --no-install-recommends linux-image-amd64 initramfs-tools \
        systemd-sysv libpam-systemd dbus polkitd libbpf1 libelf1t64 python3-pexpect python3-pyotp util-linux passwd
      apt-get clean
    '
    ;;
  fedora)
    image=${FEDORA_IMAGE:?}
    setup='
      dnf install -y --setopt=install_weak_deps=False kernel-core kernel-modules-core dracut \
        systemd systemd-udev dbus-broker polkit libbpf elfutils-libelf shadow-utils util-linux \
        python3-pexpect python3-pyotp rpm findutils procps-ng
      dnf clean all
      kernel=$(ls /usr/lib/modules | sort -V | tail -1)
      cp -L "/usr/lib/modules/$kernel/vmlinuz" /boot/vmlinuz-ci
      dracut --force --no-hostonly --add-drivers "virtio_blk virtio_pci ext4" /boot/initrd.img-ci "$kernel"
    '
    ;;
  *) exit 1 ;;
esac
container=$(docker create "$image" bash -euc "$setup")
trap 'docker rm -f "$container" >/dev/null' EXIT
docker start -a "$container"
test "$(docker inspect -f '{{.State.ExitCode}}' "$container")" = 0
mkdir "$guest"
docker export "$container" | sudo tar --numeric-owner -xf - -C "$guest"
# Container detection would skip kernel filesystem mounts in the booted VM.
sudo unlink "$guest/.dockerenv" 2>/dev/null || test ! -e "$guest/.dockerenv"
sudo mkdir -p "$guest/var/tmp" "$guest/srv" "$guest/run" "$guest/proc" "$guest/sys" "$guest/dev"
sudo chmod 1777 "$guest/var/tmp"
sudo truncate -s 0 "$guest/etc/machine-id"
sudo ln -sfn /usr/lib/systemd/system/multi-user.target "$guest/etc/systemd/system/default.target"
