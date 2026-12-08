#!/bin/sh
# Prepare the installer in the current directory. The caller keeps the private
# boot directory until the host has finished building the Alpine initramfs.
set -eu
stage=${RDP_INSTALLER_BOOT_DIR:?}
helper=$1
base=https://raw.githubusercontent.com/bin456789/reinstall
revision=6372fa0b27ab302eb7e4cb998fdfdf8f5ba9b22d

download() {
    curl -fLsS -o "$2" "$1" || wget -qO "$2" "$1"
}

layout=$(sh "$helper" probe)
if [ "$layout" = standard ]; then
    download "$base/main/reinstall.sh" "$stage/host"
else
    # probe emits only a validated kernel device name and a typed disk identity.
    read -r provider disk identity <<EOF
$layout
EOF
    [ "$provider" = linode ] && [ -n "$disk" ] && [ -n "$identity" ] || exit 1
    echo '[RDP_LINODE_RAW]'
    download "$base/$revision/reinstall.sh" "$stage/reinstall.upstream"
    download "$base/$revision/trans.sh" "$stage/trans.upstream"
    download "$base/$revision/windows-setup.bat" "$stage/windows-setup.upstream"
    (cd "$stage" && sha256sum -c <<'CHECKSUMS'
3778d43b718297e91bc0c345f90108393103fa64f800f5db88c7d57e73ba08fc  reinstall.upstream
1b5b1d0551183380d00eb2fb93357cca63f40b026c851f9183f9a36eaa90fda7  trans.upstream
d7c0f8cc77ab95b43af31b953c6d460b2c2797e05bb523ee5208c479483cb163  windows-setup.upstream
CHECKSUMS
    )
    cp "$helper" "$stage/initrd-linode-disk.sh"
    # WinPE can quick-format the existing OS partition in place. Keep its
    # number, start sector, and the ROM boot area across all Setup reboots.
    awk '
        { line=$0; sub(/\r$/, "", line) }
        line == "(if \"%BootType%\"==\"efi\" (" { diskpart=1 }
        diskpart && line == ") else (" { bios=1 }
        bios && line == "    echo delete part override" { deleted++; next }
        bios && line == "    echo create part primary" { created++; next }
        bios && line == "    echo format fs=ntfs quick" { formatted++ }
        line == ")) > X:\\diskpart.txt" { diskpart=0; bios=0 }
        { print }
        END { if (diskpart || deleted != 1 || created != 1 || formatted != 1) exit 1 }
    ' "$stage/windows-setup.upstream" > "$stage/linode-startnet.cmd"

    awk -v upstream="$base/$revision" -v disk="$disk" -v identity="$identity" '
        /^confhome=/    { print "confhome=" upstream; home++; next }
        /^confhome_cn=/ { print "confhome_cn="; mirror++; next }
        /^find_main_disk\(\) \{$/ {
            print "xda=" disk
            print "main_disk=" identity
            print "_bootloader_type=grub"
            disk_hook++
        }
        $0 == "    curl -Lo $initrd_dir/trans.sh $confhome/trans.sh" {
            print "    cp \"$RDP_INSTALLER_BOOT_DIR/linode-trans.sh\" \"$initrd_dir/trans.sh\""
            print "    mkdir -p \"$initrd_dir/configs\""
            print "    cp \"$RDP_INSTALLER_BOOT_DIR/initrd-linode-disk.sh\" \"$initrd_dir/configs/rdp-linode-disk.sh\""
            print "    cp \"$RDP_INSTALLER_BOOT_DIR/linode-startnet.cmd\" \"$initrd_dir/configs/rdp-linode-startnet.cmd\""
            initrd++; next
        }
        { print }
        END { if (home != 1 || mirror != 1 || disk_hook != 1 || initrd != 1) exit 1 }
    ' "$stage/reinstall.upstream" > "$stage/host"

    awk '
        /^find_xda\(\) \{$/ {
            print
            print "    apk add blkid lsblk sfdisk grub-bios e2fsprogs syslinux || error_and_exit \"Cannot install Linode disk and BIOS boot tools.\""
            print "    xda=$(sh /configs/rdp-linode-disk.sh resolve \"$main_disk\" \"$(get_config rdp-linode-ptuuid 2>/dev/null || :)\") || error_and_exit \"[RDP_LINODE_DISK_UNSAFE]\""
            print "    sh /configs/rdp-linode-disk.sh rom-prepare /configs/rdp-linode-rom || error_and_exit \"[RDP_LINODE_BOOT_UNSUPPORTED]\""
            replacing=1; resolver++; next
        }
        replacing { if ($0 == "}") { print; replacing=0 }; next }
        $0 == "    if [ -z \"$xda\" ]; then" { print "    unset xda"; lookup++ }
        $0 == "            mount_part_for_iso_installer" {
            print "            new_id=$(sh /configs/rdp-linode-disk.sh partition-id \"$xda\" \"$main_disk\") || error_and_exit \"[RDP_LINODE_DISK_UNSAFE]\""
            print "            set_config rdp-linode-ptuuid \"$new_id\""
            retry++
        }
        $0 == "        info \"Unmount install.wim\"" {
            print "        sh /configs/rdp-linode-disk.sh windows-grub /wim/rdp-linode \"$main_disk\" || error_and_exit \"[RDP_LINODE_BOOT_UNSUPPORTED]\""
            menu++
        }
        $0 == "    download $confhome/windows-setup.bat $startnet_cmd" {
            print "    cp /configs/rdp-linode-startnet.cmd \"$startnet_cmd\""
            startnet++; next
        }
        $0 == "        grub-install --target i386-pc --boot-directory=\"$(get_path_in_correct_case /os/boot)\" /dev/$xda" {
            print "        win_grub=/os/rdp-linode"
            print "        win_loader=$(get_path_in_correct_case /os/bootmgr)"
            print "        sh /configs/rdp-linode-disk.sh windows-grub \"$win_grub\" \"$main_disk\" /usr/lib/grub/i386-pc \"${win_loader##*/}\" || error_and_exit \"[RDP_LINODE_BOOT_UNSUPPORTED]\""
            print "        sh /configs/rdp-linode-disk.sh rom-install \"$xda\" \"$(xda os)\" \"$main_disk\" \"$(get_config rdp-linode-ptuuid)\" /configs/rdp-linode-rom \"$win_grub\" \"$win_loader\" || error_and_exit \"[RDP_LINODE_BOOT_UNSUPPORTED]\""
            winpe_menu=1; rom++; next
        }
        winpe_menu { if ($0 == "EOF") winpe_menu=0; next }
        { print }
        END { if (resolver != 1 || replacing || lookup != 1 || retry != 1 || menu != 1 || rom != 1 || startnet != 1 || winpe_menu) exit 1 }
    ' "$stage/trans.upstream" > "$stage/linode-trans.sh"
fi
chmod 700 "$stage/host"
mv -f "$stage/host" reinstall.sh
