#!/bin/sh
set -eu
# Run in a disposable x86_64 Alpine chroot with an empty /sys and no attached
# disks. Copy scripts/linode_disk.sh to /check/linode_disk.sh first. Required
# packages: grub-bios, syslinux, e2fsprogs, sfdisk, blkid, ntfs-3g-progs,
# wimlib, xorriso and qemu-system-x86_64. All /dev/vd* below are regular files.
cd /check
[ -f linode_disk.sh ] && [ ! -e /dev/vda ] && [ ! -e /dev/vda1 ] &&
    [ ! -e /dev/vdb ] && [ ! -d /sys/dev/block ] || {
    echo 'Run this test in a fresh, diskless Alpine chroot.' >&2; exit 2
}
mkdir -p /check/iso/boot/grub /check/bin /sys/class/block/vda1
echo 1 >/sys/class/block/vda1/partition
sh linode_disk.sh rom-prepare /check/stage
truncate -s 96M /dev/vda
truncate -s 1M /dev/vdb
sfdisk /dev/vda <<'PARTITIONS'
label: dos
label-id: 0x83722564
unit: sectors

start=2048, size=131072, type=7, bootable
start=133120, type=7
PARTITIONS
cat >/check/bin/lsblk <<'LSBLK'
#!/bin/sh
case "$*" in
    '-dnro NAME,TYPE') printf 'vdb disk\nvda disk\n';;
    '-bdnro SIZE,RO /dev/vda') echo '100663296 0';;
    '-dnro LOG-SEC /dev/vda') echo 512;;
    '-dnro PKNAME /dev/vda1') echo vda;;
    *) echo "unhandled lsblk: $*" >&2; exit 1;;
esac
LSBLK
chmod 755 /check/bin/lsblk
PATH=/check/bin:$PATH
export PATH
identity=linode-ext4:00112233-4455-6677-8899-aabbccddeeff:100663296
prepare_ntfs() {
    label=$1
    loader_name=$2
    mkdir -p "/check/$label/Boot"
    sh linode_disk.sh windows-grub "/check/$label/rdp-linode" "$identity" /usr/lib/grub/i386-pc "$loader_name"
    # A real-mode stand-in uses QEMU's debug console to prove GRUB ntldr handed
    # control to the loader on this specific NTFS volume.
    loader="/check/$label/$loader_name"
    : >"$loader"
    for value in $(printf '%s' "$label" | od -An -tu1); do
        byte=$(printf '%03o' "$value")
        printf '\260' >>"$loader"
        printf "\\$byte" >>"$loader"
        printf '\346\351' >>"$loader"
    done
    printf '\260\020\346\364\372\364\353\375' >>"$loader"
    truncate -s 4096 "$loader"
    wimcapture "/check/$label" "/check/$label.wim" >/dev/null
    truncate -s 64M /dev/vda1
    mkntfs -Q -F -s 512 -p 2048 -L "$label" /dev/vda1 >/dev/null 2>&1
    wimapply "/check/$label.wim" 1 /dev/vda1 >/dev/null
    dd if=/dev/vda1 of=/dev/vda bs=1M seek=1 conv=notrunc 2>/dev/null
}
prepare_ntfs WINPE BoOtMgR
truncate -s 31M /check/install.ntfs
mkntfs -Q -F -s 512 -p 133120 -L inst_test /check/install.ntfs >/dev/null 2>&1
dd if=/check/install.ntfs of=/dev/vda bs=1M seek=65 conv=notrunc 2>/dev/null
sfdisk --dump /dev/vda > /check/orig.pt
dd if=/dev/vda bs=1M skip=1 2>/dev/null | sha256sum > /check/partitions.sha
sh linode_disk.sh rom-install vda vda1 "$identity" 83722564 /check/stage /check/WINPE/rdp-linode /check/WINPE/BoOtMgR
dd if=/dev/vda bs=1M skip=1 2>/dev/null | sha256sum | cmp - /check/partitions.sha
cat >/check/iso/boot/grub/grub.cfg <<'GRUB'
serial --unit=0 --speed=115200
terminal_output serial
set root=hd0
unset prefix
configfile ($root)/boot/grub/grub.cfg
echo ROM_LOOKUP_FAILED
halt
GRUB
grub-mkrescue --modules='biosdisk part_msdos ext2 ntfs configfile ntldr search search_fs_file' -o rom.iso iso > /check/build-iso.log 2>&1 || { cat /check/build-iso.log; exit 1; }
boot_image() {
    label=$1
    rc=0
    timeout 35 qemu-system-x86_64 -machine pc,accel=tcg -m 128 -display none -net none -no-reboot \
        -drive file=/dev/vda,format=raw,if=ide,snapshot=on -cdrom rom.iso -boot order=d \
        -serial "file:/check/$label.serial" -debugcon "file:/check/$label.debug" \
        -device isa-debug-exit,iobase=0xf4,iosize=0x04 > /check/qemu.log 2>&1 || rc=$?
    if [ "$rc" != 33 ] || [ "$(cat "/check/$label.debug")" != "$label" ]; then
        cat /check/qemu.log "/check/$label.serial" "/check/$label.debug" >&2
        echo "QEMU exit $rc for $label" >&2; exit 1
    fi
    echo "BIOS GRUB from raw hd0 handed off to $label"
}
boot_image WINPE
ntfs_before=$(blkid -p -s UUID -o value /dev/vda1)
sleep 1
prepare_ntfs WINDOWS bootmgr
[ "$(blkid -p -s UUID -o value /dev/vda1)" != "$ntfs_before" ]
sfdisk --dump /dev/vda | cmp - /check/orig.pt
grub-fstest -r loop0 /dev/vda cmp /boot/grub/grub.cfg /check/stage/tree/boot/grub/grub.cfg
boot_image WINDOWS
echo "The installer partition and partition table remain intact."
dd if=/dev/vda bs=1M skip=65 2>/dev/null | cmp - /check/install.ntfs

# An insufficient pre-partition gap must fail before changing any disk byte.
sfdisk --wipe never /dev/vda >/dev/null <<'SMALL_GAP'
label: dos
label-id: 0x83722564
unit: sectors

start=63, size=131072, type=7, bootable
start=133120, type=7
SMALL_GAP
before=$(sha256sum /dev/vda)
if sh linode_disk.sh rom-install vda vda1 "$identity" 83722564 /check/stage /check/WINPE/rdp-linode /check/WINPE/BoOtMgR; then exit 1; fi
[ "$(sha256sum /dev/vda)" = "$before" ]
echo "Insufficient alignment was rejected before any write."
