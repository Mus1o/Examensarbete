#!/usr/bin/env bash
# Writes a cloud-init setting into an Ubuntu cloud image and saves it as qcow2.
#   prepare-image.sh <source.img> <output.qcow2>
#
# Ubuntu cloud images boot without an initrd, so the CD-ROM driver loads late.
# cloud-init's ds-identify then runs before the OpenNebula context CD is visible,
# finds no datasource and turns cloud-init off: the VM gets no IP, hostname or
# SSH key. With a single datasource in the list, ds-identify skips that check.
set -euo pipefail

src=$1
out=$2
work=$(mktemp -d /var/tmp/molnlab-image.XXXXXX)
loop=""

cleanup() {
  mountpoint -q "$work/root" && umount "$work/root"
  [[ -n "$loop" ]] && losetup -d "$loop"
  rm -rf "$work"
}
trap cleanup EXIT

qemu-img convert -O raw "$src" "$work/disk.raw"
loop=$(losetup --find --show --partscan "$work/disk.raw")
udevadm settle
mkdir "$work/root"
# Partition 1 is the root file system in Ubuntu cloud images.
mount "${loop}p1" "$work/root"
cat > "$work/root/etc/cloud/cloud.cfg.d/99_opennebula.cfg" <<'CFG'
# Added by Molnbyggarna: always use the OpenNebula context CD (see prepare-image.sh).
datasource_list: [ OpenNebula, None ]
CFG
umount "$work/root"
losetup -d "$loop"
loop=""
qemu-img convert -c -O qcow2 "$work/disk.raw" "$out.tmp"
mv "$out.tmp" "$out"
