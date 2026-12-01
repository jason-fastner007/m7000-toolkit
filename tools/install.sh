#!/usr/bin/env bash
# Install M7000 Battery Guard (SGM41513) and optionally Dropbear SSH over ADB.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

INSTALL_SSH=1
INSTALL_NOBATT_FLAGS=1
DISABLE_UPDATES=1
SSH_PUBKEY=""
OPENWRT_DROPBEAR_BASE="https://downloads.openwrt.org/releases/21.02.7/targets/sunxi/cortexa7/packages"

usage() {
    cat << EOF
Usage: $(basename "$0") [options]

Options:
  --no-ssh              Skip installing Dropbear SSH server
  --pubkey FILE         SSH public key file to authorize (default: ~/.ssh/id_*.pub)
  --keep-nobatt-stock   Do not modify product.charge.shutdown_no_battery_support
  --keep-updates        Do not disable TP-Link cloud/OTA update daemons
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-ssh) INSTALL_SSH=0; shift ;;
        --pubkey) SSH_PUBKEY="$2"; shift 2 ;;
        --keep-nobatt-stock) INSTALL_NOBATT_FLAGS=0; shift ;;
        --keep-updates) DISABLE_UPDATES=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

command -v adb >/dev/null || { echo "Error: 'adb' not found in PATH." >&2; exit 1; }

if ! adb devices | grep -q $'\tdevice$'; then
    echo "Error: No M7000 detected via ADB. Run 'python3 tools/unlock.py' first." >&2
    exit 1
fi

echo "[*] Checking target hardware..."
BOARD=$(adb shell "uci get product.info.board_type 2>/dev/null || true" | tr -d '\r\n')
if [[ "$BOARD" != "asr1803e" && "$BOARD" != "asr1803" ]]; then
    echo "[!] Warning: Expected board_type 'asr1803e', got '${BOARD:-unknown}'."
    read -r -p "Continue anyway? [y/N] " ans
    [[ "${ans,,}" == "y" ]] || exit 1
fi

echo "[*] Backing up /etc/config/product on device (if not already backed up)..."
adb shell '[ -f /etc/config/product.bak ] || cp /etc/config/product /etc/config/product.bak'

if [[ "$INSTALL_NOBATT_FLAGS" -eq 1 ]]; then
    echo "[*] Setting product.charge.shutdown_no_battery_support=0 and battery_always_good=1..."
    adb shell '
        uci set product.charge.shutdown_no_battery_support="0"
        uci set product.charge.battery_always_good="1"
        uci commit product
    '
fi

if [[ "$DISABLE_UPDATES" -eq 1 ]]; then
    echo "[*] Disabling TP-Link cloud/OTA update daemons (cloud_client, cloud_brd) and blocking update hosts..."
    adb shell '
        /etc/init.d/start_cloud_client stop 2>/dev/null || true
        /etc/init.d/start_cloud_client disable 2>/dev/null || true
        /etc/init.d/start_cloud_brd stop 2>/dev/null || true
        /etc/init.d/start_cloud_brd disable 2>/dev/null || true
        [ -f /etc/hosts.bak ] || cp /etc/hosts /etc/hosts.bak
        grep -vE "upgrade\.tp-link\.com|tplinkcloud\.com|m7000-toolkit-update-block" /etc/hosts > /tmp/hosts.new
        cat << EOF >> /tmp/hosts.new
# m7000-toolkit-update-block
0.0.0.0 upgrade.tp-link.com
0.0.0.0 n-deventry-gw.tplinkcloud.com
0.0.0.0 n-devs-gw.tplinkcloud.com
EOF
        mv /tmp/hosts.new /etc/hosts
    '
fi

echo "[*] Installing m7000_batt_guard (SGM41513 3.75V-3.88V storage guard)..."
adb push "$REPO_ROOT/device/usr/bin/m7000_batt_guard.sh" /usr/bin/m7000_batt_guard.sh >/dev/null
adb push "$REPO_ROOT/device/etc/init.d/m7000_batt_guard" /etc/init.d/m7000_batt_guard >/dev/null
adb shell '
    chmod 755 /usr/bin/m7000_batt_guard.sh /etc/init.d/m7000_batt_guard
    /etc/init.d/m7000_batt_guard stop 2>/dev/null || true
    /etc/init.d/m7000_batt_guard enable
    /etc/init.d/m7000_batt_guard start
'

if [[ "$INSTALL_SSH" -eq 1 ]]; then
    echo "[*] Preparing Dropbear SSH (OpenWrt 21.02 arm_cortex-a7_neon-vfpv4)..."
    TMPDIR="$(mktemp -d)"
    trap 'rm -rf "$TMPDIR"' EXIT

    KEYS_FILE="$TMPDIR/authorized_keys"
    if [[ -n "$SSH_PUBKEY" ]]; then
        [[ -f "$SSH_PUBKEY" ]] || { echo "Error: Pubkey not found: $SSH_PUBKEY" >&2; exit 1; }
        cat "$SSH_PUBKEY" > "$KEYS_FILE"
    else
        shopt -s nullglob
        PUBS=("$HOME"/.ssh/id_*.pub)
        shopt -u nullglob
        if [[ ${#PUBS[@]} -eq 0 ]]; then
            echo "Error: No ~/.ssh/id_*.pub found. Pass --pubkey FILE or use --no-ssh." >&2
            exit 1
        fi
        cat "${PUBS[@]}" > "$KEYS_FILE"
        echo "    -> Authorizing keys: ${PUBS[*]}"
    fi

    PKG_NAME="$(curl -fsSL "$OPENWRT_DROPBEAR_BASE/Packages" | awk '/^Filename: dropbear_/{print $2; exit}')"
    [[ -n "$PKG_NAME" ]] || { echo "Error: Could not find dropbear package on downloads.openwrt.org" >&2; exit 1; }
    echo "    -> Downloading $PKG_NAME..."
    curl -fsSL "$OPENWRT_DROPBEAR_BASE/$PKG_NAME" -o "$TMPDIR/dropbear.ipk"

    if command -v bsdtar >/dev/null; then
        bsdtar -xf "$TMPDIR/dropbear.ipk" -C "$TMPDIR" data.tar.gz
    else
        tar -xzf "$TMPDIR/dropbear.ipk" -C "$TMPDIR" ./data.tar.gz 2>/dev/null || \
        ar x "$TMPDIR/dropbear.ipk" --output="$TMPDIR" data.tar.gz
    fi
    tar -xzf "$TMPDIR/data.tar.gz" -C "$TMPDIR" ./usr/sbin/dropbear

    adb push "$TMPDIR/usr/sbin/dropbear" /usr/sbin/dropbear >/dev/null
    adb push "$KEYS_FILE" /tmp/m7000_authorized_keys >/dev/null
    adb push "$REPO_ROOT/device/etc/init.d/m7000_ssh" /etc/init.d/m7000_ssh >/dev/null

    adb shell '
        chmod 755 /usr/sbin/dropbear /etc/init.d/m7000_ssh
        ln -sf /usr/sbin/dropbear /usr/bin/dropbearkey
        ln -sf /usr/sbin/dropbear /usr/bin/dbclient
        ln -sf /usr/sbin/dropbear /usr/bin/scp
        mkdir -p /etc/dropbear /root/.ssh
        chmod 700 /etc/dropbear /root/.ssh
        cp /tmp/m7000_authorized_keys /etc/dropbear/authorized_keys
        cp /tmp/m7000_authorized_keys /root/.ssh/authorized_keys
        chmod 600 /etc/dropbear/authorized_keys /root/.ssh/authorized_keys
        rm -f /tmp/m7000_authorized_keys
        /etc/init.d/m7000_ssh stop 2>/dev/null || true
        /etc/init.d/m7000_ssh enable
        /etc/init.d/m7000_ssh start
    '
fi

sleep 2
echo ""
echo "=== Verification ==="
adb shell '
    echo "Battery Guard:"
    cat /tmp/batt_guard.status 2>/dev/null || echo "(waiting for first poll)"
    echo "Listening SSH:"
    netstat -tulnp 2>/dev/null | grep ":22 " || echo "(not installed)"
    echo "Overlay Free Space:"
    df -h /overlay
'
echo ""
echo "[+] Installation complete!"
if [[ "$INSTALL_SSH" -eq 1 ]]; then
    echo "    Connect via SSH (when on M7000 Wi-Fi or USB RNDIS): ssh root@192.168.0.1"
fi
