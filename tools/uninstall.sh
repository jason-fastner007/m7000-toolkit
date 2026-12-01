#!/usr/bin/env bash
# Cleanly uninstall m7000-toolkit mods and restore stock battery & USB settings.
set -euo pipefail

LOCK_ADB=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --lock-adb) LOCK_ADB=1; shift ;;
        -h|--help)
            echo "Usage: $(basename "$0") [--lock-adb]"
            echo "  --lock-adb  Also revert usb_enum.enum.mode back to 'user' (disables ADB on next reboot)"
            exit 0
            ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

command -v adb >/dev/null || { echo "Error: 'adb' not found in PATH." >&2; exit 1; }
adb devices | grep -q $'\tdevice$' || { echo "Error: No M7000 detected via ADB." >&2; exit 1; }

echo "[*] Removing m7000_batt_guard and m7000_ssh..."
adb shell '
    if [ -x /etc/init.d/m7000_batt_guard ]; then
        /etc/init.d/m7000_batt_guard stop 2>/dev/null || true
        /etc/init.d/m7000_batt_guard disable 2>/dev/null || true
    fi
    if [ -x /etc/init.d/m7000_ssh ]; then
        /etc/init.d/m7000_ssh stop 2>/dev/null || true
        /etc/init.d/m7000_ssh disable 2>/dev/null || true
    fi
    rm -f /usr/bin/m7000_batt_guard.sh /etc/init.d/m7000_batt_guard /tmp/batt_guard.status
    rm -f /etc/init.d/m7000_ssh /usr/sbin/dropbear /usr/bin/dropbearkey /usr/bin/dbclient /usr/bin/scp
    rm -rf /etc/dropbear /root/.ssh

    # Re-enable stock charging immediately on SGM41513
    cur=$(i2cget -f -y 0 0x1a 0x01 2>/dev/null || true)
    case "$cur" in
        0x*) i2cset -f -y 0 0x1a 0x01 "$(printf "0x%02x" $(( cur | 0x10 )))" 2>/dev/null || true ;;
    esac
    i2cset -f -y 0 0x1a 0x04 0x78 2>/dev/null || true

    if [ -f /etc/config/product.bak ]; then
        cp /etc/config/product.bak /etc/config/product
        rm -f /etc/config/product.bak
        echo "Restored /etc/config/product from backup."
    fi

    if [ -f /etc/hosts.bak ]; then
        cp /etc/hosts.bak /etc/hosts
        rm -f /etc/hosts.bak
        echo "Restored /etc/hosts from backup."
    else
        grep -vE "tplinkcloud\.com|m7000-toolkit-update-block|^0\.0\.0\.0 upgrade\.tp-link\.com" /etc/hosts > /tmp/hosts.new
        mv /tmp/hosts.new /etc/hosts
    fi
    /etc/init.d/start_cloud_brd enable 2>/dev/null || true
    /etc/init.d/start_cloud_client enable 2>/dev/null || true
'

if [[ "$LOCK_ADB" -eq 1 ]]; then
    echo "[*] Reverting usb_enum.enum.mode back to 'user'..."
    adb shell '
        uci set usb_enum.enum.mode="user"
        uci commit usb_enum
        cp /NVM/normalSim.nvm /NVM/AntTunerConfig.nvm 2>/dev/null || true
    '
fi

echo "[+] Uninstall complete. Reboot the M7000 to return fully to stock state."
