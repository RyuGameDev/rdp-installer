#!/bin/sh
# Used on the running Linux host and again before Alpine partitions any disk.
set -eu
export LC_ALL=C

disk_error() { echo '[RDP_LINODE_DISK_UNSAFE]' >&2; exit 1; }
boot_error() { echo '[RDP_LINODE_BOOT_UNSUPPORTED]' >&2; exit 1; }

field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }
valid_uuid() { printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'; }
valid_mbr_id() { printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{8}$'; }

# sfdisk reads the actual partition table even when the ROM boot filesystem
# is also present on the whole disk.
dos_id() {
    table=$(sfdisk --dump "$1" 2>/dev/null) || return 1
    printf '%s\n' "$table" | grep -qx 'label: dos' || return 1
    printf '%s\n' "$table" | sed -n 's/^label-id: 0x\([0-9a-f]\{8\}\)$/\1/p'
}

parse_identity() {
    case "$1" in linode-ext4:*:*) ;; *) disk_error ;; esac
    identity=${1#linode-ext4:}
    uuid=${identity%:*}
    bytes=${identity##*:}
    valid_uuid "$uuid" || disk_error
    case "$bytes" in ''|0*|*[!0-9]*) disk_error ;; esac
}

resolve_disk() (
    parse_identity "$1"
    mbr_id=$2
    if [ -n "$mbr_id" ]; then valid_mbr_id "$mbr_id" || disk_error; fi
    disks=$(lsblk -dnro NAME,TYPE) || disk_error
    match=''
    while read -r name type; do
        [ "$type" = disk ] || continue
        case "$name" in ''|*[!a-zA-Z0-9_-]*) disk_error ;; esac
        device=/dev/$name
        if [ -n "$mbr_id" ]; then
            [ "$(dos_id "$device")" = "$mbr_id" ] || continue
        else
            if signature=$(blkid -p -o export "$device"); then :; else
                [ "$?" -eq 2 ] && continue
                disk_error
            fi
            [ -z "$(field "$signature" PTTYPE)" ] && [ "$(field "$signature" TYPE)" = ext4 ] &&
                [ "$(field "$signature" UUID)" = "$uuid" ] || continue
            [ "$(lsblk -nr -o TYPE "$device")" = disk ] || disk_error
        fi
        [ -z "$match" ] && [ "$(lsblk -bdnro SIZE,RO "$device")" = "$bytes 0" ] || disk_error
        match=$name
    done <<EOF
$disks
EOF
    [ -n "$match" ] || disk_error
    printf '%s\n' "$match"
)

partition_id() (
    disk=$1
    id=$(dos_id "/dev/$disk") || disk_error
    valid_mbr_id "$id" && [ "$(resolve_disk "$2" "$id")" = "$disk" ] || disk_error
    printf '%s\n' "$id"
)

probe() (
    sysroot=${1%/}
    if ! grep -iqx Linode "$sysroot/sys/class/dmi/id/sys_vendor" "$sysroot/sys/class/dmi/id/bios_vendor" 2>/dev/null; then
        if grep -iq UpCloud "$sysroot/sys/class/dmi/id/sys_vendor" 2>/dev/null; then echo standard; exit 0; fi
        case "$(cloud-id 2>/dev/null || :)" in linode|akamai) ;; *) echo standard; exit 0 ;; esac
    fi
    source=$(findmnt -ne -o SOURCE --target /) || disk_error
    root=$(readlink -f "$source") || disk_error
    type=$(lsblk -dnro TYPE "$root") || disk_error
    case "$type" in disk) ;; part|lvm|crypt|raid*|md|mpath) echo standard; exit 0 ;; *) disk_error ;; esac
    signature=$(blkid -p -o export "$root") || disk_error
    if [ -n "$(field "$signature" PTTYPE)" ]; then echo standard; exit 0; fi
    [ "$(field "$signature" TYPE)" = ext4 ] || disk_error
    bytes=$(lsblk -bdnro SIZE "$root") || disk_error
    token="linode-ext4:$(field "$signature" UUID):$bytes"
    disk=$(resolve_disk "$token" '') || exit 1
    [ "/dev/$disk" = "$root" ] || disk_error

    # A Linode-supplied Linux kernel ignores the guest's one-time GRUB entry.
    [ "$(uname -m)" = x86_64 ] && [ ! -d "$sysroot/sys/firmware/efi" ] || boot_error
    [ "$(lsblk -dnro LOG-SEC "$root")" = 512 ] || boot_error
    case "$(uname -r)" in *linode*) boot_error ;; esac
    grep -Eq '(^| )BOOT_IMAGE=' "$sysroot/proc/cmdline" || boot_error
    for tool in mkconfig reboot editenv; do
        command -v "grub-$tool" >/dev/null || command -v "grub2-$tool" >/dev/null || boot_error
    done
    root_dev=$(findmnt -nro MAJ:MIN --target /) || boot_error
    for cfg in "$sysroot/boot/grub/grub.cfg" "$sysroot/boot/grub2/grub.cfg"; do
        [ -f "$cfg" ] && grep -qw load_env "$cfg" && grep -qw next_entry "$cfg" && grep -Fq custom.cfg "$cfg" || continue
        [ "$(findmnt -nro MAJ:MIN --target "$cfg")" = "$root_dev" ] || boot_error
        printf '%s %s %s\n' linode "$disk" "$token"
        exit 0
    done
    boot_error
)

windows_grub() (
    directory=$1
    parse_identity "$2"
    loader_name=${4:-bootmgr}
    [ "$(printf '%s' "$loader_name" | tr 'A-Z' 'a-z')" = bootmgr ] || boot_error
    # Windows Setup recreates the OS partition. Put the marker and menu into
    # install.wim so both are present on the newly formatted Windows volume.
    marker=rdp-linode-$uuid.tag
    mkdir -p "$directory"
    [ ! -e "$directory/grub.cfg" ] || [ -f "$directory/$marker" ] || boot_error
    # A BIOS GRUB core may still load its modules from the OS partition.
    [ -f "$3/ntldr.mod" ] && [ -f "$3/ntfs.mod" ] || boot_error
    mkdir -p "$directory/i386-pc"
    cp "$3"/*.mod "$3"/*.lst "$directory/i386-pc/"
    : > "$directory/$marker"
    cat > "$directory/grub.cfg" <<EOF
set timeout=0
set default=0
menuentry 'Windows' {
    insmod part_msdos
    insmod ntfs
    if [ -f /rdp-linode/$marker ]; then
        insmod ntldr
        for loader in /$loader_name /BOOTMGR /Bootmgr /BootMgr; do
            if [ -f "\$loader" ]; then
                if ntldr "\$loader"; then boot; fi
            fi
        done
        insmod chain
        chainloader +1
        boot
    fi
}
EOF
)

# Linode's BIOS ROM opens /boot/grub/grub.cfg on the WHOLE disk. After Windows
# gets an MBR this is a different GRUB device from the first NTFS partition.
# ext2 leaves the first 1024 bytes unused. A 512 KiB filesystem fits wholly
# inside the 1 MiB alignment gap before partition 1, including after WinPE
# re-formats that partition. The two filesystems never share data blocks.
rom_prepare() (
    stage=$1
    mkdir -p "$stage/tree/boot/grub"
    cat > "$stage/tree/boot/grub/grub.cfg" <<'GRUB'
set root="${root},msdos1"
set prefix=($root)/rdp-linode
configfile $prefix/grub.cfg
GRUB
    grub-script-check "$stage/tree/boot/grub/grub.cfg"
    dd if=/dev/zero of="$stage/rom.ext2" bs=1024 count=512 2>/dev/null
    mke2fs -q -F -t ext2 -b 1024 -N 32 -m 0 -O none -d "$stage/tree" "$stage/rom.ext2"
    grub-fstest -r loop0 "$stage/rom.ext2" cmp /boot/grub/grub.cfg "$stage/tree/boot/grub/grub.cfg"
    for mbr in /usr/share/syslinux/mbr.bin /usr/lib/syslinux/mbr/mbr.bin /usr/lib/syslinux/mbr.bin; do
        [ -f "$mbr" ] && [ "$(wc -c < "$mbr")" -eq 440 ] || continue
        cp "$mbr" "$stage/mbr.bin"
        exit 0
    done
    boot_error
)

rom_install() (
    disk=$1
    part=$2
    identity=$3
    id=$4
    stage=$5
    dev=/dev/$disk
    valid_mbr_id "$id" && [ "$(resolve_disk "$identity" "$id")" = "$disk" ] || disk_error
    [ "$(lsblk -dnro LOG-SEC "$dev")" = 512 ] || disk_error
    [ "$(lsblk -dnro PKNAME "/dev/$part")" = "$disk" ] &&
        [ "$(cat "/sys/class/block/$part/partition")" = 1 ] || disk_error
    layout=$(sfdisk --dump "$dev") || disk_error
    # Check every partition before writing a single byte to the alignment gap.
    printf '%s\n' "$layout" | awk '
        /^\/dev\// {
            if ($0 !~ /start=[ ]*[0-9]+,/) exit 1
            split($0, a, "start="); if ((a[2]+0) < 2048) exit 1
            n++
        }
        END { if (n != 2) exit 1 }
    ' || disk_error
    [ "$(wc -c < "$stage/rom.ext2")" -eq 524288 ] &&
        [ "$(wc -c < "$stage/mbr.bin")" -eq 440 ] || boot_error
    sync
    # Read the staged WinPE menu and loader through the same GRUB filesystem
    # drivers before installing the whole-disk entry that delegates to them.
    grub-fstest -r loop0,msdos1 "$dev" cmp /rdp-linode/grub.cfg "$6/grub.cfg" || boot_error
    # GRUB's NTFS lookup can be case-sensitive even on a nocase Linux mount.
    # Check the actual loader name supplied by the Windows media.
    [ -s "$7" ] && grub-fstest -r loop0,msdos1 "$dev" cmp "/${7##*/}" "$7" || boot_error
    dd if="$dev" of="$stage/mbr-tail" bs=1 skip=440 count=72 2>/dev/null
    dd if="$stage/mbr.bin" of="$dev" bs=440 count=1 conv=notrunc,fsync
    dd if="$stage/rom.ext2" of="$dev" bs=1024 skip=1 seek=1 count=511 conv=notrunc,fsync
    dd if="$dev" bs=1 skip=440 count=72 2>/dev/null | cmp - "$stage/mbr-tail" || disk_error
    [ "$(sfdisk --dump "$dev")" = "$layout" ] || disk_error
    grub-fstest -r loop0 "$dev" cmp /boot/grub/grub.cfg "$stage/tree/boot/grub/grub.cfg" || boot_error
    grub-fstest -r loop0,msdos1 "$dev" cmp /rdp-linode/grub.cfg "$6/grub.cfg" || boot_error
    echo '[RDP_LINODE_ROM_READY]'
)

case "${1:-}" in
    probe) probe "${2:-/}" ;;
    resolve) resolve_disk "$2" "${3:-}" ;;
    partition-id) partition_id "$2" "$3" ;;
    windows-grub) windows_grub "$2" "$3" "${4:-/usr/lib/grub/i386-pc}" "${5:-bootmgr}" ;;
    rom-prepare) rom_prepare "$2" ;;
    rom-install) shift; rom_install "$@" ;;
    *) exit 2 ;;
esac
