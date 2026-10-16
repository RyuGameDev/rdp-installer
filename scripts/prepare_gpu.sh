#!/bin/sh
# Embed the Windows payload into trans.sh before the initrd is packed.
# This file is shared by the CLI, Express and Vercel installer paths.
set -eu

REINSTALL_FILE=${1:?reinstall.sh path required}
PAYLOAD_FILE=${2:?PowerShell payload path required}
[ -s "$REINSTALL_FILE" ] && [ -s "$PAYLOAD_FILE" ] || {
    echo '[ERROR] File installer atau payload Chrome WARP tidak ditemukan.' >&2
    exit 1
}
if grep -q 'RDP_CHROME_WARP_HOOK' "$REINSTALL_FILE"; then
    echo '[OK] Hook Chrome WARP sudah tersedia.'
    exit 0
fi
HOOK_COUNT=$(grep -Ec '^[[:space:]]*chmod a\+x \$initrd_dir/trans\.sh([[:space:]].*)?$' "$REINSTALL_FILE" || true)
[ "$HOOK_COUNT" = 1 ] || {
    echo '[ERROR] Anchor initrd upstream berubah; instalasi dihentikan sebelum reboot.' >&2
    exit 1
}

PATCH_FILE=$(mktemp "${TMPDIR:-/tmp}/rdp-chrome-warp.XXXXXX")
{
    cat <<'EOF_PATCH_START'
#!/bin/sh
set -eu
TRANS_FILE=${1:?trans.sh path required}
[ -s "$TRANS_FILE" ] || { echo '[ERROR] trans.sh tidak ditemukan.' >&2; exit 1; }
if grep -q 'RDP_CHROME_WARP_PAYLOAD' "$TRANS_FILE"; then exit 0; fi
if grep -q 'windows-gpu.bat' "$TRANS_FILE"; then
    echo '[ERROR] trans.sh masih berisi patch GPU lama; gunakan upstream yang bersih.' >&2
    exit 1
fi
# Insert after networking and other startup scripts, before either GPO or SetupComplete.
ANCHOR_COUNT=$(grep -c '^[[:space:]]*if \$use_gpo; then[[:space:]]*$' "$TRANS_FILE" || true)
[ "$ANCHOR_COUNT" = 1 ] || { echo '[ERROR] Anchor startup Windows berubah.' >&2; exit 1; }
TMP_FILE=$(mktemp)
trap 'rm -f "$TMP_FILE"' EXIT
while IFS= read -r line || [ -n "$line" ]; do
    trimmed=${line#"${line%%[![:space:]]*}"}
    trimmed=${trimmed%"${trimmed##*[![:space:]]}"}
    if [ "$trimmed" = 'if $use_gpo; then' ]; then
        cat <<'EOF_GPU_INJECTION' >> "$TMP_FILE"
    # RDP_CHROME_WARP_PAYLOAD: bundled locally, no private GitHub download.
    cat <<'EOF_RDP_CHROME_PS1' > "$os_dir/enable_software_gpu.ps1"
EOF_PATCH_START
    cat "$PAYLOAD_FILE"
    printf '\nEOF_RDP_CHROME_PS1\n'
    cat <<'EOF_PATCH_END'
    cat <<'EOF_GPU_BAT' > "$os_dir/windows-gpu.bat"
@echo off
powershell.exe -ExecutionPolicy RemoteSigned -NoLogo -NoProfile -NonInteractive -File "%~dp0enable_software_gpu.ps1" -Unattended > "%SystemDrive%\gpu_install.log" 2>&1
set "gpu_exit=%errorlevel%"
if not "%gpu_exit%"=="0" exit /b %gpu_exit%
del "%~f0"
EOF_GPU_BAT
    unix2dos "$os_dir/windows-gpu.bat"
    bats="$bats windows-gpu.bat"
EOF_GPU_INJECTION
    fi
    printf '%s\n' "$line" >> "$TMP_FILE"
done < "$TRANS_FILE"
# Keep upstream permissions and the literal backslashes in comments/commands.
cat "$TMP_FILE" > "$TRANS_FILE"
EOF_PATCH_END
} > "$PATCH_FILE"
chmod +x "$PATCH_FILE"

TMP_REINSTALL=$(mktemp)
trap 'rm -f "$TMP_REINSTALL"' EXIT
while IFS= read -r line || [ -n "$line" ]; do
    trimmed=${line#"${line%%[![:space:]]*}"}
    trimmed=${trimmed%"${trimmed##*[![:space:]]}"}
    case "$trimmed" in
        'chmod a+x $initrd_dir/trans.sh'|'chmod a+x $initrd_dir/trans.sh'[[:space:]]*)
            printf '    sh "%s" "$initrd_dir/trans.sh" || exit 1 # RDP_CHROME_WARP_HOOK\n' "$PATCH_FILE" >> "$TMP_REINSTALL"
            ;;
    esac
    printf '%s\n' "$line" >> "$TMP_REINSTALL"
done < "$REINSTALL_FILE"
cat "$TMP_REINSTALL" > "$REINSTALL_FILE"
echo '[OK] Payload Chrome ANGLE/WARP disertakan untuk startup Windows setelah konfigurasi jaringan.'
