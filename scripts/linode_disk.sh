#!/bin/sh
# Used on the running Linux host and again before Alpine partitions any disk.
set -eu
export LC_ALL=C

disk_error() { echo '[RDP_LINODE_DISK_UNSAFE]' >&2; exit 1; }
boot_error() { echo '[RDP_LINODE_BOOT_UNSUPPORTED]' >&2; exit 1; }

field() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }
valid_uuid() { printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'; }
valid_mbr_id() { printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{8}$'; }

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
        if signature=$(blkid -p -o export "$device"); then
            table=$(field "$signature" PTTYPE)
        else
            [ "$?" -eq 2 ] && continue  # no signature on a blank disk
            disk_error
        fi
        if [ -n "$mbr_id" ]; then
            [ "$table" = dos ] && [ "$(field "$signature" PTUUID)" = "$mbr_id" ] || continue
        else
            [ -z "$table" ] && [ "$(field "$signature" TYPE)" = ext4 ] &&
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
    signature=$(blkid -p -o export "/dev/$disk") || disk_error
    [ "$(field "$signature" PTTYPE)" = dos ] || disk_error
    id=$(field "$signature" PTUUID)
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
    insmod search_fs_file
    if search --no-floppy --file --set=root /boot/grub/$marker; then
        insmod ntldr
        if ntldr /bootmgr; then
            boot
        fi
        insmod chain
        chainloader +1
        boot
    fi
}
EOF
)

case "${1:-}" in
    probe) probe "${2:-/}" ;;
    resolve) resolve_disk "$2" "${3:-}" ;;
    partition-id) partition_id "$2" "$3" ;;
    windows-grub) windows_grub "$2" "$3" "${4:-/usr/lib/grub/i386-pc}" ;;
    *) exit 2 ;;
esac
