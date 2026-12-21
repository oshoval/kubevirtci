#!/bin/bash
set -euo pipefail

if [[ $# != 4 ]]; then
  echo "Usage: $0 QEMU_BINARY LINUX_DRIVER_DIRECTORY OUTPUT_IMAGE BASE_IMAGE" >&2
  exit 1
fi

script_dir=$(dirname "$(realpath "$0")")
repo_dir=$(realpath "$script_dir/../../..")
qemu_binary=$(realpath "$1")
driver_dir=$(realpath "$2")
test -x "$qemu_binary"
test -f "$driver_dir/virtio_net.c"
test -f "$driver_dir/virtio_net_sriov.h"
runtime=("${KUBEVIRTCI_RUNTIME:-podman}")
if [[ ${runtime[0]} == podman && -n ${KUBEVIRTCI_PODMAN_SOCKET:-} ]]; then
  runtime+=(--remote --url="unix://$KUBEVIRTCI_PODMAN_SOCKET")
fi
context=$(mktemp -d)
builder="virtio-sriov-driver-build-$$"
cleanup() {
  "${runtime[@]}" rm -f "$builder" >/dev/null 2>&1 || true
  rm -rf "$context"
}
trap cleanup EXIT

"${runtime[@]}" run -d --name "$builder" --device /dev/kvm \
  --security-opt label=disable --entrypoint /bin/bash "$4" -c 'sleep infinity'
"${runtime[@]}" exec "$builder" mkdir -p /native-source /native-kernel
"${runtime[@]}" cp "$driver_dir/virtio_net.c" "$builder:/native-source/virtio_net.c"
"${runtime[@]}" cp "$driver_dir/virtio_net_sriov.h" "$builder:/native-source/virtio_net_sriov.h"
"${runtime[@]}" cp "$script_dir/build-driver.sh" "$builder:/native-source/build-driver.sh"
# Variables in this script expand inside the disposable build container.
# shellcheck disable=SC2016
"${runtime[@]}" exec "$builder" bash -ec '
  if test -x /usr/libexec/qemu-kvm.stock-local; then
    export LIBGUESTFS_HV=/usr/libexec/qemu-kvm.stock-local
  fi
  export LIBGUESTFS_BACKEND=direct LIBGUESTFS_BACKEND_SETTINGS=force_kvm
  virt-customize --network -a /disk01.qcow2 \
    --mkdir /tmp/kubevirtci-virtio-net \
    --upload /native-source/virtio_net.c:/tmp/kubevirtci-virtio-net/virtio_net.c \
    --upload /native-source/virtio_net_sriov.h:/tmp/kubevirtci-virtio-net/virtio_net_sriov.h \
    --upload /native-source/build-driver.sh:/tmp/kubevirtci-virtio-net/build-driver.sh \
    --run-command "bash /tmp/kubevirtci-virtio-net/build-driver.sh"
  virt-get-kernel --unversioned-names -a /disk01.qcow2 -o /native-kernel
  cmp /vmlinuz /native-kernel/vmlinuz
  shopt -s nullglob
  ramdisks=(/native-kernel/initrd* /native-kernel/initramfs*)
  test "${#ramdisks[@]}" = 1
  cp "${ramdisks[0]}" /native-initrd.img
'
"${runtime[@]}" cp "$builder:/disk01.qcow2" "$context/disk01.qcow2"
"${runtime[@]}" cp "$builder:/native-initrd.img" "$context/initrd.img"
install -m 0755 "$qemu_binary" "$context/qemu-kvm"
install -m 0755 "$repo_dir/cluster-provision/centos10/scripts/vm.sh" "$context/vm.sh"
"${runtime[@]}" build --build-arg "BASE_IMAGE=$4" \
  -f "$script_dir/Containerfile" -t "$3" "$context"
