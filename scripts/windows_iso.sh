#!/bin/sh
# Shared by the web runner, CLI and Alpine. Only used for the two Pro presets.
rdp_iso_config() {
    RDP_ISO_BACKUP=
    RDP_ISO_HASH=
    case "$1" in
        1)
            RDP_ISO_URL='https://download2260.mediafire.com/3lz3gapfhflgOzk9-jeKyy4xJ8Od_IjAXEe7FBku_4OdlrTyfI0RyXq4hKIxxZwl77C9DW3i9XJDwMdGNyKHZDxZXmcTasj_L4WDQH5-irQffvqW1VHwSQnTbU_71QqkoohTnQpzJWrzRcXCbDMZ5g4A2HL6ZJUTXMcEQ3bQ9Q_m/ix0fqxqit0axc27/Windows+10.iso'
            RDP_ISO_BYTES=4893900800
            ;;
        2)
            RDP_ISO_URL='https://download1335.mediafire.com/eujtct1wtimgmvK6oCwRPRDlyfJGMvVBP_T4FZybNLxEaLH4rFBl8nqH1jnZEihoeYi2b3fN-Te2RU5xsm-XyfJPrfBo7si7Rlb8oVhq5AJMhnUuFhmFhHGAfWrzUDqGgKihlfCftoiY83mvhyco4_dA--0eBI8Gjqg5JR3JjdsT/683twcm95nytyt9/Windows11_Client_x64_en-us_26300_9457.iso'
            RDP_ISO_BYTES=9047330816
            RDP_ISO_HASH=bd4307df32bc8af33b39ccecb1174aeb345386630f89a2b86c7a4e36b55ea650
            RDP_ISO_BACKUP='https://software-static.download.prss.microsoft.com/dbazure/888969d5-f34g-4e03-ac9d-1f9786c66749/26200.6584.250915-1905.25h2_ge_release_svc_refresh_CLIENT_CONSUMER_x64FRE_en-us.iso'
            RDP_ISO_BACKUP_BYTES=7736125440
            RDP_ISO_BACKUP_HASH=d141f6030fed50f75e2b03e1eb2e53646c4b21e5386047cb860af5223f102a32
            ;;
        *) return 1 ;;
    esac
}

rdp_iso_event() {
    local report_url report_key report_file=/configs/rdp-iso-report
    printf '[RDP_ISO_%s] %s\n' "$1" "$2" >&2
    # The browser can be closed during the host probe and Linux SSH disappears
    # at reboot. Send only fixed event codes from either stage, best effort.
    if [ -n "${RDP_INSTALLER_BOOT_DIR:-}" ]; then report_file="$RDP_INSTALLER_BOOT_DIR/iso-report"; fi
    [ -s "$report_file" ] || return 0
    read -r report_url report_key < "$report_file" || return 0
    timeout 6 wget -q -O /dev/null --header='Content-Type: application/json' \
        --post-data="{\"isoReport\":\"$1\",\"key\":\"$report_key\"}" "$report_url" >/dev/null 2>&1 || :
}

rdp_iso_try() {
    local phase=$1 bytes=$2 hash=$3 path=$4 headers
    if [ "$phase" = probe ]; then
        # A stale MediaFire URL may redirect to an HTML page with HTTP 200.
        headers=$(command curl -fsIL --proto '=https' --proto-redir '=https' \
            --connect-timeout 8 --max-time 20 --max-redirs 4 "$iso") || return 1
        printf '%s\n' "$headers" | awk -v bytes="$bytes" '
            { sub(/\r$/, "") }
            /^HTTP\// { status=$2; len=0; binary=0 }
            tolower($1) == "content-length:" { len=$2 }
            tolower($1) == "content-type:" { binary=(tolower($2) ~ /^application\/(x-iso9660-image|octet-stream)(;|$)/) }
            END { exit !(status==200 && binary && len==bytes) }
        ' || return 1
        # Preserve the upstream ISO type/architecture probe and its img-test.
        (test_url_grace "$iso" iso) >/dev/null 2>&1
        return $?
    fi

    # The fourth argument asks upstream to return on failure instead of exiting.
    download "$iso" "$path" false true || return 1
    [ "$(stat -c %s "$path")" = "$bytes" ] || return 1
    if [ -n "$hash" ]; then
        printf '%s  %s\n' "$hash" "$path" | sha256sum -c - >/dev/null 2>&1
    fi
}

rdp_iso_select() {
    local preset=$1 phase=$2 path=${3:-}
    rdp_iso_config "$preset" || return 1
    # If the host already chose Microsoft, keep that choice across reboot.
    if [ -z "$RDP_ISO_BACKUP" ] || [ "$iso" != "$RDP_ISO_BACKUP" ]; then
        iso=$RDP_ISO_URL
        if rdp_iso_try "$phase" "$RDP_ISO_BYTES" "$RDP_ISO_HASH" "$path"; then return 0; fi
        if [ "$preset" = 1 ]; then
            rdp_iso_event STOP10 'ISO Windows 10 dari MediaFire tidak tersedia atau tidak lengkap. Instalasi dihentikan.'
            return 1
        fi
        rdp_iso_event FALLBACK 'ISO Windows 11 dari MediaFire gagal. Beralih ke Microsoft 25H2 (26200.6584).'
        # Never resume the smaller backup into the primary ISO or its aria2 state.
        if [ "$phase" = download ]; then rm -f -- "$path" "$path.aria2" || return 1; fi
        iso=$RDP_ISO_BACKUP
    fi
    if rdp_iso_try "$phase" "$RDP_ISO_BACKUP_BYTES" "$RDP_ISO_BACKUP_HASH" "$path"; then return 0; fi
    rdp_iso_event STOP11 'ISO cadangan Microsoft juga gagal. Instalasi Windows 11 dihentikan.'
    return 1
}

# Run during initramfs assembly, before the first reboot. Never size the
# installer partition from a temporary error page. The primary is the larger ISO.
rdp_iso_initrd() {
    local preset=$1 dir=$2 stage=$RDP_INSTALLER_BOOT_DIR
    rdp_iso_config "$preset" || return 1
    mkdir -p "$dir/configs" || return 1
    cp "$stage/windows_iso.sh" "$dir/configs/rdp-iso.sh" || return 1
    if [ -s "$stage/iso-report" ]; then cp "$stage/iso-report" "$dir/configs/rdp-iso-report" || return 1; fi
    awk -v preset="$preset" -v bytes="$RDP_ISO_BYTES" '
        $0 == "        if ! size_bytes=$(get_link_file_size \"$iso\"); then" {
            sizing++; skip=1; print "        size_bytes=" bytes; next
        }
        skip && /^ *(#|size_bytes=)/ { next }
        skip && $0 == "        fi" { skip=0; next }
        skip { exit 1 }
        $0 == "    download $iso /os/windows.iso" {
            print "    . /configs/rdp-iso.sh"
            print "    rdp_iso_select " preset " download /os/windows.iso || error_and_exit \"Windows ISO unavailable\""
            fetch++; next
        }
        { print }
        END { if (sizing != 1 || skip || fetch != 1) exit 1 }
    ' "$dir/trans.sh" > "$stage/iso-trans.sh" || return 1
    cat "$stage/iso-trans.sh" > "$dir/trans.sh"
}

rdp_prepare_iso() {
    rdp_iso_config "$1" || return 1
    awk -v preset="$1" '
        $0 == "    setos_windows() {" { windows=1 }
        $0 == "    }" { windows=0 }
        windows && $0 == "                test_url \"$iso\" iso" {
            print "                . \"$RDP_INSTALLER_BOOT_DIR/windows_iso.sh\""
            print "                rdp_iso_select " preset " probe || exit 1"
            probe++; next
        }
        /^    chmod a\+x \$initrd_dir\/trans\.sh( |$)/ {
            print "    . \"$RDP_INSTALLER_BOOT_DIR/windows_iso.sh\""
            print "    rdp_iso_initrd " preset " \"$initrd_dir\" || exit 1"
            hook++
        }
        { print }
        END { if (probe != 1 || hook != 1) exit 1 }
    ' reinstall.sh > "$RDP_INSTALLER_BOOT_DIR/iso-host.sh" || {
        echo '[ERROR] Struktur installer ISO berubah. Instalasi dihentikan sebelum reboot.' >&2
        return 1
    }
    cat "$RDP_INSTALLER_BOOT_DIR/iso-host.sh" > reinstall.sh
}
