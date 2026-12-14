#!/usr/bin/env bash
# Writes the cloud-init settings below into an Ubuntu cloud image and saves it as qcow2.
#   prepare-image.sh <source.img> <output.qcow2>
#
# Ubuntu cloud images boot without an initrd, so the CD-ROM loads late: the SATA
# driver (ahci) is a module that udev loads during boot, and the OpenNebula
# context CD shows up about 12 s after power-on. cloud-init can start before that.
# Two settings make it wait for the CD:
#  1. datasource_list with a single datasource: ds-identify then enables
#     cloud-init without looking for the CD itself.
#  2. A step before cloud-init's local stage that loads the CD drivers and waits
#     up to 30 s for the CD labelled CONTEXT. Without it cloud-init sometimes
#     searches about a second too early, finds nothing and the VM gets no IP,
#     hostname or SSH key.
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
root=$work/root

cat > "$root/etc/cloud/cloud.cfg.d/99_opennebula.cfg" <<'CFG'
# Added by Molnbyggarna: always use the OpenNebula context CD (see prepare-image.sh).
datasource_list: [ OpenNebula, None ]
CFG

cat > "$root/usr/local/sbin/molnlab-wait-context" <<'SH'
#!/bin/sh
# Added by Molnbyggarna: runs before cloud-init's local stage and waits until the
# OpenNebula context CD (label CONTEXT) is visible (see prepare-image.sh).
modprobe -qa ahci sr_mod isofs
i=0
while [ "$i" -lt 30 ]; do
  if blkid -tLABEL=CONTEXT -odevice > /dev/null 2>&1; then
    echo "molnlab: context CD found after ${i} s"
    exit 0
  fi
  i=$((i + 1))
  sleep 1
done
echo "molnlab: no context CD after 30 s, cloud-init continues without it" >&2
exit 0
SH
chmod 0755 "$root/usr/local/sbin/molnlab-wait-context"

mkdir -p "$root/etc/systemd/system/cloud-init-local.service.d"
cat > "$root/etc/systemd/system/cloud-init-local.service.d/10-molnlab-wait-context.conf" <<'UNIT'
# Added by Molnbyggarna: wait for the OpenNebula context CD (see prepare-image.sh).
[Service]
ExecStartPre=-/usr/local/sbin/molnlab-wait-context
UNIT

umount "$root"
losetup -d "$loop"
loop=""
qemu-img convert -c -O qcow2 "$work/disk.raw" "$out.tmp"
mv "$out.tmp" "$out"
