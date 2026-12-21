#!/bin/bash
set -euo pipefail

# Run offline inside the provider guest filesystem through virt-customize.
source_dir=/tmp/kubevirtci-virtio-net
kernel_release=$(find /lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)
test -n "$kernel_release"
dnf install -y "kernel-devel-$kernel_release" gcc make elfutils-libelf-devel
printf 'obj-m := virtio_net.o\n' > "$source_dir/Makefile"
make -C "/lib/modules/$kernel_release/build" M="$source_dir" modules
test "$(modinfo -F vermagic "$source_dir/virtio_net.ko" | cut -d ' ' -f 1)" = "$kernel_release"
install -D -m 0644 "$source_dir/virtio_net.ko" "/lib/modules/$kernel_release/updates/virtio_net.ko"
printf 'options virtio_net experimental_sriov=1\n' > /etc/modprobe.d/virtio-net-sriov.conf
depmod -a "$kernel_release"
test "$(modinfo -k "$kernel_release" -F filename virtio_net)" = "/lib/modules/$kernel_release/updates/virtio_net.ko"
dracut --force --no-hostonly --add-drivers virtio_net \
  --include /etc/modprobe.d/virtio-net-sriov.conf /etc/modprobe.d/virtio-net-sriov.conf \
  "/boot/initramfs-$kernel_release.img" "$kernel_release"
lsinitrd "/boot/initramfs-$kernel_release.img" | grep 'updates/virtio_net.ko'
lsinitrd "/boot/initramfs-$kernel_release.img" | grep 'etc/modprobe.d/virtio-net-sriov.conf'
rm -rf "$source_dir"
