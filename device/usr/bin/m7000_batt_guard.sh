#!/bin/sh
# M7000 Battery Guard (SGM41513 @ i2c-0 0x1a)
#
# Prevents 24/7 battery swelling on the TP-Link M7000 V3 (ASR1803):
#   - Disables continuous charging (REG01 CHG_CONFIG=0) so the router runs
#     directly from USB 5V via the SGM41513's internal NVDC buck converter,
#     while the battery only buffers brief LTE TX current spikes.
#   - Enforces a hardware charge voltage ceiling (REG04=0x08 -> 3.888V).
#   - Gently tops up only if voltage drops below 3.75V (~35%), stopping
#     again at 3.88V (~60%) — the ideal Li-Ion storage voltage window.
#   - Writes status strictly to RAM (/tmp/batt_guard.status) to avoid NAND wear.

I2C_BUS=0
I2C_ADDR=0x1a
LOW_MV=3750      # Start gentle recharge below 3.75V (~35%)
HIGH_MV=3880     # Stop charging above 3.88V (~60%)
VREG_HEX=0x08    # SGM41513 hardware ceiling: 3.856V + 1*32mV = 3.888V
INTERVAL=15
STATUS_FILE=/tmp/batt_guard.status

STATE="PAUSED"

set_chg() {
    want="$1" # 0 = off, 1 = on
    cur=$(i2cget -f -y $I2C_BUS $I2C_ADDR 0x01 2>/dev/null) || return 1
    case "$cur" in
        0x*) ;;
        *) return 1 ;;
    esac
    if [ "$want" = "0" ]; then
        new=$(printf '0x%02x' $(( cur & 0xef )))
    else
        new=$(printf '0x%02x' $(( cur | 0x10 )))
    fi
    if [ "$new" != "$cur" ]; then
        i2cset -f -y $I2C_BUS $I2C_ADDR 0x01 "$new" 2>/dev/null
    fi
    # Always enforce hardware VREG ceiling (3.888V)
    cur_vreg=$(i2cget -f -y $I2C_BUS $I2C_ADDR 0x04 2>/dev/null) || return 0
    if [ "$cur_vreg" != "$VREG_HEX" ]; then
        i2cset -f -y $I2C_BUS $I2C_ADDR 0x04 "$VREG_HEX" 2>/dev/null
    fi
}

while true; do
    usb=$(cat /sys/class/power_supply/usb/online 2>/dev/null || echo 0)
    mv=$(cat /sys/class/power_supply/battery/voltage_now 2>/dev/null || echo 0)
    temp=$(cat /sys/class/power_supply/battery/temp 2>/dev/null || echo 0)

    case "$mv" in
        *[!0-9]*|"") mv=0 ;;
    esac

    if [ "$usb" = "1" ]; then
        if [ "$mv" -lt 2500 ]; then
            # No battery present -> keep charging OFF (prevents coil whine)
            STATE="NO_BATT"
            set_chg 0
        else
            if [ "$STATE" = "CHARGING" ]; then
                if [ "$mv" -ge "$HIGH_MV" ]; then
                    STATE="PAUSED"
                fi
            else
                if [ "$mv" -le "$LOW_MV" ]; then
                    STATE="CHARGING"
                else
                    STATE="PAUSED"
                fi
            fi

            if [ "$STATE" = "CHARGING" ]; then
                set_chg 1
            else
                set_chg 0
            fi
        fi
    else
        STATE="ON_BATT"
    fi

    r01=$(i2cget -f -y $I2C_BUS $I2C_ADDR 0x01 2>/dev/null || echo "?")
    r04=$(i2cget -f -y $I2C_BUS $I2C_ADDR 0x04 2>/dev/null || echo "?")
    r08=$(i2cget -f -y $I2C_BUS $I2C_ADDR 0x08 2>/dev/null || echo "?")
    echo "time=$(date '+%H:%M:%S') state=$STATE usb=$usb mv=${mv}mV temp=${temp}C reg01=$r01 reg04=$r04 reg08=$r08" > "$STATUS_FILE"

    sleep $INTERVAL
done
