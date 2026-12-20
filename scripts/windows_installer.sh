#!/usr/bin/env bash
# ==============================================================================
# WINDOWS AUTO INSTALLER FOR LINUX VPS (Ubuntu / Debian / CentOS / Alma / Rocky)
# Powered by bin456789/reinstall & Alpine Netboot RAM Engine
# ==============================================================================

set -e
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# Color definitions
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# Default values
DEFAULT_USER="Ryudev"
DEFAULT_PASS="ryudev"
DEFAULT_RDP_PORT="3389"
DEFAULT_OS_CHOICE="1"

# Preset ISO URLs (Fast direct mirrors / Cloudflare R2 / Internet Archive)
ISO_WIN10="https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/Windows10Pro.iso"
ISO_WIN11="https://software-static.download.prss.microsoft.com/dbazure/888969d5-f34g-4e03-ac9d-1f9786c66749/26200.6584.250915-1905.25h2_ge_release_svc_refresh_CLIENT_CONSUMER_x64FRE_en-us.iso"
ISO_TINY10="https://archive.org/download/tiny-10-23-h2-x64/tiny10%2023h2%20x64.iso"
ISO_TINY11="https://archive.org/download/tiny-11-23-h2-x64/tiny11%2023h2%20x64.iso"
ISO_SERVER2022="https://software-static.download.prss.microsoft.com/sg/download/888969d5-f34g-4e03-ac9d-1f9786c66749/SERVER_EVAL_x64FRE_en-us.iso"
ISO_SERVER2025="https://software-static.download.prss.microsoft.com/dbazure/998969d5-f34g-4e03-ac9d-1f9786c66749/26100.32230.260111-0550.lt_release_svc_refresh_SERVER_EVAL_x64FRE_en-us.iso"

# Parse CLI arguments if provided
OS_CHOICE=""
CUSTOM_ISO=""
TARGET_USER=""
TARGET_PASS=""
TARGET_PORT=""
ENABLE_GPU=""
DISABLE_WINDOWS_UPDATE=false
DISABLE_CRASH_REBOOT=false
AUTO_CONFIRM=false
IS_UPCLOUD=false

while [[ "$#" -gt 0 ]]; do
    case $1 in
        --os) OS_CHOICE="$2"; shift ;;
        --iso) CUSTOM_ISO="$2"; shift ;;
        --user|--username) TARGET_USER="$2"; shift ;;
        --pass|--password) TARGET_PASS="$2"; shift ;;
        --port|--rdp-port) TARGET_PORT="$2"; shift ;;
        --gpu|--enable-gpu) ENABLE_GPU=true ;;
        --no-gpu) ENABLE_GPU=false ;;
        --upcloud) IS_UPCLOUD=true ;;
        --disable-windows-update) DISABLE_WINDOWS_UPDATE=true ;;
        --disable-crash-reboot) DISABLE_CRASH_REBOOT=true ;;
        -y|--yes) AUTO_CONFIRM=true ;;
        --help|-h)
            echo "Usage: $0 [options]"
            echo "  --os <1-7>          Pilihan OS (1: Win10, 2: Win11, 3: Tiny10, 4: Tiny11, 5: Srv2022, 6: Srv2025, 7: Custom ISO)"
            echo "  --iso <url>         Custom direct ISO URL"
            echo "  --user <name>       Windows Username (Default: Ryudev)"
            echo "  --pass <password>   Windows RDP Password (Default: ryudev)"
            echo "  --port <port>       Windows RDP Port (Default: 3389)"
            echo "  --gpu               Siapkan Chrome ANGLE / D3D11 WARP"
            echo "  --no-gpu            Jangan konfigurasi Chrome WARP"
            echo "  --upcloud           Optimasi khusus UpCloud Free Trial (Direct HTTPS 443)"
            echo "  --disable-windows-update  Matikan Windows Update otomatis (update manual diperlukan)"
            echo "  --disable-crash-reboot    Matikan restart setelah BSOD (pemulihan manual)"
            echo "  -y, --yes           Langsung install tanpa prompt konfirmasi"
            exit 0
            ;;
        *) echo "Unknown parameter: $1"; exit 1 ;;
    esac
    shift
done

clear
echo -e "${CYAN}=====================================${NC}"
echo -e "${BOLD}${GREEN}     WINDOWS AUTO INSTALLER v8.2     ${NC}"
echo -e "${CYAN}=====================================${NC}"

# Detect Public IP
IP_VPS=$(curl -s4 icanhazip.com || curl -s4 ifconfig.me || curl -s4 api.ipify.org || echo "Unknown")

# Interactive menu if OS_CHOICE not passed
if [ -z "$OS_CHOICE" ]; then
    echo -e "${BOLD}Pilih OS yang mau diinstall:${NC}"
    echo -e " [1] Windows 10 Pro (Original)"
    echo -e " [2] Windows 11 Pro (Original)"
    echo -e " [3] Tiny10 23H2 x64 (Ringan - Win10)"
    echo -e " [4] Tiny11 24H2 x64 (Ringan - Win11)"
    echo -e " [5] Windows Server 2022"
    echo -e " [6] Windows Server 2025 Datacenter"
    echo -e " [7] Custom Windows ISO URL"
    echo -e "${CYAN}=====================================${NC}"
    read -rp "Masukkan pilihan [1-7] (Default: 1): " OS_CHOICE
    OS_CHOICE=${OS_CHOICE:-$DEFAULT_OS_CHOICE}
fi

# Determine OS configuration
SELECTED_NAME=""
SELECTED_ISO=""
FALLBACK_BUILD=""

case "$OS_CHOICE" in
    1)
        SELECTED_NAME="Windows 10 Pro"
        SELECTED_ISO="$ISO_WIN10"
        FALLBACK_BUILD="Windows 10 Pro"
        ;;
    2)
        SELECTED_NAME="Windows 11 Pro"
        SELECTED_ISO="$ISO_WIN11"
        FALLBACK_BUILD="Windows 11 Pro"
        ;;
    3)
        SELECTED_NAME="Tiny10 23H2 x64"
        SELECTED_ISO="$ISO_TINY10"
        FALLBACK_BUILD="Windows 10 Pro"
        ;;
    4)
        SELECTED_NAME="Tiny11 24H2 x64"
        SELECTED_ISO="$ISO_TINY11"
        FALLBACK_BUILD="Windows 11 Pro"
        ;;
    5)
        SELECTED_NAME="Windows Server 2022"
        SELECTED_ISO="$ISO_SERVER2022"
        FALLBACK_BUILD="Windows Server 2022 SERVERDATACENTER"
        ;;
    6)
        SELECTED_NAME="Windows Server 2025 Datacenter"
        SELECTED_ISO="$ISO_SERVER2025"
        FALLBACK_BUILD="Windows Server 2025 SERVERDATACENTER"
        ;;
    7)
        SELECTED_NAME="Custom Windows ISO"
        if [ -n "$CUSTOM_ISO" ]; then
            SELECTED_ISO="$CUSTOM_ISO"
        else
            read -rp "Masukkan Direct URL ISO Windows: " SELECTED_ISO
        fi
        FALLBACK_BUILD="Windows 10 Pro"
        ;;
    *)
        echo -e "${RED}[!] Pilihan tidak valid, keluar.${NC}"
        exit 1
        ;;
esac

# Interactive Username / Password / Port if not supplied
if [ -z "$TARGET_USER" ]; then
    read -rp "Username Windows [Default: Ryudev]: " TARGET_USER
    TARGET_USER=${TARGET_USER:-$DEFAULT_USER}
fi

if [ -z "$TARGET_PASS" ]; then
    read -rp "Password Windows [Default: ryudev]: " TARGET_PASS
    TARGET_PASS=${TARGET_PASS:-$DEFAULT_PASS}
fi

if [ -z "$TARGET_PORT" ]; then
    read -rp "Port RDP [Default: 3389]: " TARGET_PORT
    TARGET_PORT=${TARGET_PORT:-$DEFAULT_RDP_PORT}
fi

if [ -z "$ENABLE_GPU" ]; then
    read -rp "Siapkan Chrome ANGLE / D3D11 WARP? (Y/n): " GPU_INPUT
    if [[ "$GPU_INPUT" =~ ^[Nn]$ ]]; then
        ENABLE_GPU=false
    else
        ENABLE_GPU=true
    fi
fi

echo -e "\n${CYAN}=====================================${NC}"
echo -e "OS dipilih : ${BOLD}${GREEN}$SELECTED_NAME${NC}"
echo -e "Username   : ${BOLD}$TARGET_USER${NC}"
echo -e "Password   : ${BOLD}$TARGET_PASS${NC}"
echo -e "RDP Port   : ${BOLD}$TARGET_PORT${NC}"
echo -e "SSH Port   : 22"
echo -e "IP VPS     : ${BOLD}${YELLOW}$IP_VPS${NC}"
echo -e "Auto GPU   : ${BOLD}$([ "$ENABLE_GPU" = true ] && echo -e "${GREEN}Aktif (Chrome ANGLE/WARP)${NC}" || echo "Nonaktif")${NC}"
echo -e "Provider   : ${BOLD}$([ "$IS_UPCLOUD" = true ] && echo -e "${YELLOW}UpCloud (Khusus Free Trial)${NC}" || echo "Standard VPS")${NC}"
echo -e "${CYAN}=====================================${NC}"
echo "Update otomatis : $([ "$DISABLE_WINDOWS_UPDATE" = true ] && echo Dinonaktifkan || echo Bawaan)"
echo "Restart crash   : $([ "$DISABLE_CRASH_REBOOT" = true ] && echo Dinonaktifkan || echo Bawaan)"
echo -e "${RED}${BOLD}WARNING: Semua data di VPS akan TERHAPUS & diformat!${NC}"

if [ "$AUTO_CONFIRM" = false ]; then
    read -rp "Yakin ingin melanjutkan? (y/N): " CONFIRM
    if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
        echo -e "${YELLOW}[*] Dibatalkan oleh pengguna.${NC}"
        exit 0
    fi
fi

if [ "$ENABLE_GPU" = true ]; then
    for asset in prepare_gpu.sh prepare_startup.sh enable_software_gpu.ps1; do
        [ -s "$SCRIPT_DIR/$asset" ] || { echo "[ERROR] File $asset tidak ditemukan. Salin seluruh folder scripts." >&2; exit 1; }
    done
fi

if [ "$DISABLE_WINDOWS_UPDATE" = true ] || [ "$DISABLE_CRASH_REBOOT" = true ]; then
    for asset in prepare_startup.sh configure_windows_policy.ps1; do
        [ -s "$SCRIPT_DIR/$asset" ] || { echo "[ERROR] File $asset tidak ditemukan." >&2; exit 1; }
    done
fi

# 1. Install Dependencies
echo -e "\n${BLUE}[*] Menginstall dependencies...${NC}"
if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    apt-get install -y curl wget extlinux mtools syslinux syslinux-common
elif command -v dnf >/dev/null 2>&1; then
    dnf install -y curl wget syslinux mtools
elif command -v yum >/dev/null 2>&1; then
    yum install -y curl wget syslinux mtools
fi
echo -e "${GREEN}[✓] Dependencies selesai${NC}"

# 2. Check ISO Reachability
echo -e "${BLUE}[*] Mengecek URL ISO...${NC}"
USE_DIRECT_ISO=false
if [ -n "$SELECTED_ISO" ]; then
    HTTP_STATUS=$(curl -sIL -o /dev/null -w "%{http_code}" "$SELECTED_ISO" || echo "000")
    if [ "$HTTP_STATUS" = "200" ] || [ "$HTTP_STATUS" = "206" ] || [ "$HTTP_STATUS" = "302" ]; then
        echo -e "${GREEN}[✓] URL ISO OK (HTTP $HTTP_STATUS)${NC}"
        USE_DIRECT_ISO=true
    else
        echo -e "${YELLOW}[!] Mirror ISO direct tidak merespon (HTTP $HTTP_STATUS).${NC}"
        echo -e "${YELLOW}[*] Akan menggunakan generator ISO upstream resmi dari Microsoft...${NC}"
        USE_DIRECT_ISO=false
    fi
fi

# 3. Download bin456789/reinstall core script
echo -e "${BLUE}[*] Mendownload script reinstall...${NC}"
RDP_INSTALLER_BOOT_DIR=$(mktemp -d /tmp/rdp-boot.XXXXXXXX)
export RDP_INSTALLER_BOOT_DIR
trap 'rm -rf -- "$RDP_INSTALLER_BOOT_DIR"' EXIT
sh "$SCRIPT_DIR/prepare_reinstall.sh" "$SCRIPT_DIR/linode_disk.sh"
echo -e "${GREEN}[✓] reinstall.sh berhasil didownload${NC}"

# Embed the same payload used by the web installers.
if [ "$DISABLE_WINDOWS_UPDATE" = true ] || [ "$DISABLE_CRASH_REBOOT" = true ]; then
    sh "$SCRIPT_DIR/prepare_startup.sh" reinstall.sh "$SCRIPT_DIR/configure_windows_policy.ps1" windows-policy "$DISABLE_WINDOWS_UPDATE" "$DISABLE_CRASH_REBOOT"
fi
if [ "$ENABLE_GPU" = true ]; then
    sh "$SCRIPT_DIR/prepare_gpu.sh" reinstall.sh "$SCRIPT_DIR/enable_software_gpu.ps1"
fi

# 4. Execute Installation Configuration
echo -e "${GREEN}[*] Menjalankan instalasi Windows...${NC}"
echo -e "${YELLOW}[*] VPS akan masuk ke Alpine Linux Netboot di RAM, memformat disk, dan menginstall driver VirtIO.${NC}"
echo -e "${YELLOW}[*] Proses ini membutuhkan waktu sekitar 15-30 menit.${NC}"

if [ "$USE_DIRECT_ISO" = true ]; then
    bash reinstall.sh windows \
        --iso="$SELECTED_ISO" \
        --image-name="$FALLBACK_BUILD" \
        --username="$TARGET_USER" \
        --password="$TARGET_PASS" \
        --rdp-port="$TARGET_PORT" \
        --allow-ping
else
    bash reinstall.sh windows \
        --image-name="$FALLBACK_BUILD" \
        --lang=en-us \
        --username="$TARGET_USER" \
        --password="$TARGET_PASS" \
        --rdp-port="$TARGET_PORT" \
        --allow-ping
fi

echo -e "\n${CYAN}=====================================${NC}"
echo -e "${GREEN}${BOLD}Install selesai disiapkan! VPS akan reboot...${NC}"
echo -e "Tunggu 15-30 menit lalu login menggunakan RDP:"
echo -e "IP VPS   : ${BOLD}${YELLOW}$IP_VPS${NC}"
echo -e "RDP Port : ${BOLD}$TARGET_PORT${NC}"
echo -e "Username : ${BOLD}$TARGET_USER${NC}"
echo -e "Password : ${BOLD}$TARGET_PASS${NC}"
echo -e "${CYAN}=====================================${NC}"
echo -e "${YELLOW}🔄 Rebooting sekarang...${NC}"

# Trigger system reboot to boot into Alpine Netboot RAM
sleep 2
echo '[RDP_REBOOTING]'
reboot
