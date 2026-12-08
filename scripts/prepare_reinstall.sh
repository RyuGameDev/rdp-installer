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
    (cd "$stage" && sha256sum -c <<'CHECKSUMS'
3778d43b718297e91bc0c345f90108393103fa64f800f5db88c7d57e73ba08fc  reinstall.upstream
1b5b1d0551183380d00eb2fb93357cca63f40b026c851f9183f9a36eaa90fda7  trans.upstream
CHECKSUMS
    )
    cp "$helper" "$stage/initrd-linode-disk.sh"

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
            initrd++; next
        }
        { print }
        END { if (home != 1 || mirror != 1 || disk_hook != 1 || initrd != 1) exit 1 }
    ' "$stage/reinstall.upstream" > "$stage/host"

    awk '
        /^find_xda\(\) \{$/ {
            print
            print "    apk add blkid lsblk grub-bios || error_and_exit \"Cannot install Linode disk and BIOS boot tools.\""
            print "    xda=$(sh /configs/rdp-linode-disk.sh resolve \"$main_disk\" \"$(get_config rdp-linode-ptuuid 2>/dev/null || :)\") || error_and_exit \"[RDP_LINODE_DISK_UNSAFE]\""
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
            print "        sh /configs/rdp-linode-disk.sh windows-grub \"$(get_path_in_correct_case /wim/boot/grub)\" \"$main_disk\" || error_and_exit \"[RDP_LINODE_BOOT_UNSUPPORTED]\""
            menu++
        }
        { print }
        END { if (resolver != 1 || replacing || lookup != 1 || retry != 1 || menu != 1) exit 1 }
    ' "$stage/trans.upstream" > "$stage/linode-trans.sh"
fi
chmod 700 "$stage/host"
mv -f "$stage/host" reinstall.sh
