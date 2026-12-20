#!/bin/sh
# Embed a named, local Windows startup payload into the upstream installer.
set -eu
REINSTALL_FILE=${1:?reinstall.sh path required}
PAYLOAD_FILE=${2:?PowerShell payload path required}
COMPONENT=${3:?startup component required}
case "$COMPONENT" in
    chrome-warp)
        MARKER=RDP_CHROME_WARP
        PS_FILE=enable_software_gpu.ps1
        BAT_FILE=windows-gpu.bat
        LOG_FILE=gpu_install.log
        PS_ARGS=-Unattended
        ;;
    windows-policy)
        MARKER=RDP_WINDOWS_POLICY
        PS_FILE=configure_windows_policy.ps1
        BAT_FILE=windows-policy.bat
        LOG_FILE=windows_policy_install.log
        PS_ARGS=-Unattended
        case "${4:-false}" in true) PS_ARGS="$PS_ARGS -DisableWindowsUpdate" ;; false) ;; *) exit 1 ;; esac
        case "${5:-false}" in true) PS_ARGS="$PS_ARGS -DisableCrashReboot" ;; false) ;; *) exit 1 ;; esac
        case "${6:-false}" in true) PS_ARGS="$PS_ARGS -DisableAccountLockout" ;; false) ;; *) exit 1 ;; esac
        case "${7:-false}" in true) PS_ARGS="$PS_ARGS -AutoApproveAdminPrompts" ;; false) ;; *) exit 1 ;; esac
        ;;
    windows-access)
        MARKER=RDP_WINDOWS_ACCESS
        PS_FILE=configure_windows_access.ps1
        BAT_FILE=windows-access.bat
        LOG_FILE=windows_access_install.log
        PS_ARGS=-Unattended
        ;;
    windows-activation)
        MARKER=RDP_WINDOWS_ACTIVATION
        PS_FILE=Windows/System32/config/rdp-activate-windows.ps1
        PS_BATCH_PATH='%SystemRoot%\System32\config\rdp-activate-windows.ps1'
        BAT_FILE=windows-activation.bat
        LOG_FILE=windows_activation.log
        PS_ARGS=-Unattended
        [ -s "$4" ] && [ "$(wc -c < "$4")" -eq 29 ] || exit 1
        ;;
    developer-tools)
        MARKER=RDP_DEVELOPER_TOOLS
        PS_FILE=Windows/System32/rdp-developer-tools.ps1
        PS_BATCH_PATH='%SystemRoot%\System32\rdp-developer-tools.ps1'
        BAT_FILE=windows-developer-tools.bat
        LOG_FILE=developer_tools_startup.log
        PS_ARGS=-Register
        ;;
    agent-stack)
        MARKER=RDP_AGENT_STACK
        # The initial payload includes uploads. Stage it inside Windows' protected config directory.
        PS_FILE=Windows/System32/config/rdp-configure_agent_stack.ps1
        PS_BATCH_PATH='%SystemRoot%\System32\config\rdp-configure_agent_stack.ps1'
        BAT_FILE=windows-agent-stack.bat
        LOG_FILE=agent_stack_install.log
        PS_ARGS=-Unattended
        ;;
    *) echo '[ERROR] Komponen startup tidak dikenal.' >&2; exit 1 ;;
esac
[ -s "$REINSTALL_FILE" ] && [ -s "$PAYLOAD_FILE" ] || { echo '[ERROR] File installer atau payload tidak ditemukan.' >&2; exit 1; }
if grep -q "${MARKER}_HOOK" "$REINSTALL_FILE"; then exit 0; fi
HOOK_COUNT=$(grep -Ec '^[[:space:]]*chmod a\+x \$initrd_dir/trans\.sh([[:space:]].*)?$' "$REINSTALL_FILE" || true)
[ "$HOOK_COUNT" = 1 ] || { echo '[ERROR] Anchor initrd upstream berubah; instalasi dihentikan sebelum reboot.' >&2; exit 1; }
PROFILE_ZIP=
if [ "$COMPONENT" = agent-stack ] && [ -n "${4:-}" ]; then
    [ -s "$4" ] || exit 1
    PROFILE_ZIP=$(mktemp "${TMPDIR:-/tmp}/rdp-profile.XXXXXX") || exit 1
    cp "$4" "$PROFILE_ZIP" || exit 1
fi

PATCH_FILE=$(mktemp "${TMPDIR:-/tmp}/rdp-startup.XXXXXX")
{
    printf '#!/bin/sh\nset -eu\nMARKER=%s\nBAT_FILE=%s\n' "$MARKER" "$BAT_FILE"
    cat <<'EOF_PATCH_START'
TRANS_FILE=${1:?trans.sh path required}
[ -s "$TRANS_FILE" ] || { echo '[ERROR] trans.sh tidak ditemukan.' >&2; exit 1; }
if grep -q "${MARKER}_PAYLOAD" "$TRANS_FILE"; then exit 0; fi
if grep -qF "$BAT_FILE" "$TRANS_FILE"; then
    echo '[ERROR] trans.sh berisi patch lama; gunakan upstream yang bersih.' >&2
    exit 1
fi
ANCHOR_COUNT=$(grep -c '^[[:space:]]*if \$use_gpo; then[[:space:]]*$' "$TRANS_FILE" || true)
[ "$ANCHOR_COUNT" = 1 ] || { echo '[ERROR] Anchor startup Windows berubah.' >&2; exit 1; }
TMP_FILE=$(mktemp)
trap 'rm -f "$TMP_FILE"' EXIT
while IFS= read -r line || [ -n "$line" ]; do
    trimmed=${line#"${line%%[![:space:]]*}"}
    trimmed=${trimmed%"${trimmed##*[![:space:]]}"}
    if [ "$trimmed" = 'if $use_gpo; then' ]; then
        cat <<'EOF_STARTUP_INJECTION' >> "$TMP_FILE"
EOF_PATCH_START
    printf '    # %s_PAYLOAD: bundled locally.\n' "$MARKER"
    if [ "$COMPONENT" = agent-stack ] || [ "$COMPONENT" = developer-tools ] || [ "$COMPONENT" = windows-activation ]; then
        printf '    rdp_agent_path="$os_dir/%s"\n' "$PS_FILE"
        printf '%s\n' '    if command -v get_path_in_correct_case >/dev/null; then rdp_agent_path=$(get_path_in_correct_case "$rdp_agent_path") || exit 1; fi'
        if [ -n "$PROFILE_ZIP" ]; then
            printf '%s\n' '    cp /configs/rdp-hermes-profile.zip "$(dirname "$rdp_agent_path")/rdp-hermes-profile.zip" || exit 1'
        fi
        if [ "$COMPONENT" = windows-activation ]; then
            printf '%s\n' '    cp /configs/rdp-windows-pro.key "$(dirname "$rdp_agent_path")/rdp-windows-pro.key" || exit 1'
            printf '%s\n' '    rm -f /configs/rdp-windows-pro.key'
        fi
        printf '    cat <<\047EOF_RDP_STARTUP_PS1\047 > "$rdp_agent_path"\n'
    else
        printf '    cat <<\047EOF_RDP_STARTUP_PS1\047 > "$os_dir/%s"\n' "$PS_FILE"
    fi
    cat "$PAYLOAD_FILE"
    printf '\nEOF_RDP_STARTUP_PS1\n'
    printf '    cat <<\047EOF_STARTUP_BAT\047 > "$os_dir/%s"\n' "$BAT_FILE"
    printf '@echo off\npowershell.exe -ExecutionPolicy RemoteSigned -NoLogo -NoProfile -NonInteractive -File "%s" %s > "%%SystemDrive%%\\%s" 2>&1\n' "${PS_BATCH_PATH:-%~dp0$PS_FILE}" "$PS_ARGS" "$LOG_FILE"
    cat <<'EOF_BATCH_END'
set "setup_exit=%errorlevel%"
if not "%setup_exit%"=="0" exit /b %setup_exit%
del "%~f0"
EOF_STARTUP_BAT
EOF_BATCH_END
    printf '    unix2dos "$os_dir/%s"\n    bats="$bats %s"\n' "$BAT_FILE" "$BAT_FILE"
    cat <<'EOF_PATCH_END'
EOF_STARTUP_INJECTION
    fi
    printf '%s\n' "$line" >> "$TMP_FILE"
done < "$TRANS_FILE"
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
            if [ -n "$PROFILE_ZIP" ]; then
                printf '    mkdir -p "$initrd_dir/configs" && cp "%s" "$initrd_dir/configs/rdp-hermes-profile.zip" || exit 1\n' "$PROFILE_ZIP" >> "$TMP_REINSTALL"
            fi
            if [ "$COMPONENT" = windows-activation ]; then
                printf '%s\n' '    mkdir -p "$initrd_dir/configs" && cp "$RDP_INSTALLER_BOOT_DIR/windows-pro.key" "$initrd_dir/configs/rdp-windows-pro.key" || exit 1' >> "$TMP_REINSTALL"
            fi
            printf '    sh "%s" "$initrd_dir/trans.sh" || exit 1 # %s_HOOK\n' "$PATCH_FILE" "$MARKER" >> "$TMP_REINSTALL"
            ;;
    esac
    printf '%s\n' "$line" >> "$TMP_REINSTALL"
done < "$REINSTALL_FILE"
cat "$TMP_REINSTALL" > "$REINSTALL_FILE"
printf '[OK] Payload %s disertakan setelah konfigurasi jaringan Windows.\n' "$COMPONENT"
