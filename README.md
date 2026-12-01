# TP-Link M7000 (V3 / ASR1803) OpenWrt Toolkit

**Zero-solder root access, LAN-only Dropbear SSH, and SGM41513 hardware battery protection (NVDC USB Power-Path / charge limiter) for the TP-Link M7000 V3 4G LTE Mobile Wi-Fi router.**

> [!WARNING]
> **Use at your own risk.** Modifying embedded router settings can void your warranty or cause unexpected behavior. All scripts in this repository only touch the writable OpenWrt `/overlay` partition and standard UCI configs — no bootloader or kernel partitions are flashed. Always take a NAND backup first (`tools/backup-nand.sh`).

---

## Tested Hardware & Firmware

| Property | Verified Target |
| --- | --- |
| **Model** | TP-Link M7000 (EU) **V3.0** (Micro-USB) |
| **SoC / Board** | **ASR1803** (`asr1803e`), Single-Core ARM Cortex-A7 @ 1.25 GHz (`armhf` / NEON / VFPv4) |
| **Cellular Modem** | **Quectel EC200A-ELAA** (LTE Cat 4) |
| **Wi-Fi Chip** | Realtek `rtl8192es` (2.4 GHz 802.11b/g/n) |
| **Charger IC** | **SG Micro SGM41513** (NVDC Power-Path 3A Switching Charger on `i2c-0` @ `0x1a`) |
| **OS / Kernel** | OpenWrt 21.02-SNAPSHOT (`mmp/asr1803`), Linux `5.4.195`, musl libc |
| **RAM / Flash** | 128 MB RAM (~96 MB Linux + 24 MB modem + 24 MB ZRAM) / 128 MB A/B NAND (~18 MB free `/overlay`) |
| **Stock Firmware** | `3.0.1 Build 240326 Rel.5n` (Modem `EC200AELAAR02A06M1G`) |

*Note: Earlier V1/V2 revisions using non-ASR chipsets are **not** supported. Newer V3.20 (USB-C) units share the same ASR1803 + U-Boot `2ecc:4e11` architecture and likely work with `unlock.py`, though V3.20 has not been directly tested yet.*

---

## Why This Project Exists

Out of the box, the TP-Link M7000:
1. **Refuses to boot without a battery** (enforced in both U-Boot and Linux `/usr/bin/state_ctrl`).
2. **Constantly charges the battery to 4.35 V** when plugged in 24/7, rapidly causing Li-Ion battery swelling ("spicy pillow").
3. **Provides no SSH or shell access** despite running a full OpenWrt Linux stack.

### What This Toolkit Gives You
- **Zero-Solder Root Access (`tools/unlock.py`):** Catches the automatic ~2.6s U-Boot Fastboot window (`2ecc:4e11`, `ASRMicro Openwrt`) when USB is plugged into the powered-off router and sends `oem factory`. U-Boot boots Linux with `tplink.fm=1`, which switches `usb_enum.enum.mode` to `debug` and starts `adbd` as `root` (persisting across reboots).
- **24/7 Battery Guard (`m7000_batt_guard`):** Controls the onboard **SGM41513** NVDC switching charger directly over I²C:
  - Disables charging (`REG01` `CHG_CONFIG=0`) by default — the router runs **directly from USB 5 V** via the SGM41513's internal buck converter while the battery only buffers millisecond LTE TX spikes in supplement mode.
  - Enforces a **hardware voltage ceiling of 3.888 V** (`REG04=0x08`) instead of TP-Link's 4.35 V.
  - Gently tops up only if the battery ever drops below **3.75 V (~35%)**, stopping again at **3.88 V (~60%)** — ideal Li-Ion storage voltage.
  - Writes status strictly to RAM (`/tmp/batt_guard.status`) to avoid NAND wear.
- **Hardened LAN-Only SSH (`m7000_ssh`):** Installs the official OpenWrt 21.02 `dropbear` binary (`arm_cortex-a7_neon-vfpv4`), bound strictly to `192.168.0.1:22` (never exposed on WAN/LTE), with password login disabled (`-s`, SSH keys only).
- **Cloud/OTA Update Blocker (enabled by default):** Disables `start_cloud_client` & `start_cloud_brd` (also freeing ~10 MB RAM) and blocks TP-Link's update/cloud domains (`upgrade.tp-link.com`, `n-deventry-gw.tplinkcloud.com`, `n-devs-gw.tplinkcloud.com`) in `/etc/hosts` so future OTA updates cannot silently lock down `oem factory` (while keeping `start_ota_bin_sync` intact for A/B slot health).
- **Read-Only NAND Backup (`tools/backup-nand.sh`)** & **Clean Uninstaller (`tools/uninstall.sh`)**.

---

## Quick Start (Linux Host)

### Prerequisites
- Linux host with `python3`, `libusb-1.0`, `adb` (`android-tools`), `curl`, and `bsdtar` (or `tar`).
- A **Micro-USB data cable** (not a charge-only cable).
- An SSH public key at `~/.ssh/id_*.pub` (unless using `--no-ssh`).

### 1. Unlock Root ADB (Zero-Solder)
Power **off** the M7000, unplug USB, then run:
```bash
python3 tools/unlock.py
```
Plug the USB cable into the powered-off M7000. The script will catch `2ecc:4e11`, send `oem factory`, and wait for root ADB:
```text
[+] Caught 2ecc:4e11 at t=12.40s!
[*] Sent 'oem factory' (rc=0, bytes=11)
[<] Bootloader reply: 'OKAY'
[+] ADB online at +21.0s!
uid=0(root) gid=0(root) ...
```

### 2. Take a Full NAND Backup (Recommended)
```bash
./tools/backup-nand.sh
```
> **Keep `./backup/` private!** It contains your unique IMEI, MAC address, and RF calibration data.

### 3. Install Battery Guard + Dropbear SSH
```bash
./tools/install.sh
```
Options:
- `./tools/install.sh --no-ssh` — install Battery Guard only
- `./tools/install.sh --pubkey ~/.ssh/my_key.pub` — specify a custom SSH public key
- `./tools/install.sh --keep-nobatt-stock` — leave `/etc/config/product` charge flags untouched
- `./tools/install.sh --keep-updates` — keep TP-Link cloud/OTA update daemons enabled

### 4. Verify & Monitor
Connect to the M7000 Wi-Fi (or USB RNDIS network) and log in via SSH:
```bash
ssh root@192.168.0.1
```
Check live Battery Guard status (via SSH or `adb shell`):
```bash
cat /tmp/batt_guard.status
# Example output:
# time=09:35:01 state=PAUSED usb=1 mv=4137mV temp=27C reg01=0x0a reg04=0x08 reg08=0x24
```
- `reg01=0x0a` → Charging **OFF** (`CHG_CONFIG=0`)
- `reg04=0x08` → Hardware max voltage cap **3.888 V**
- `reg08=0x24` → **Not Charging** + **USB Power Good**

---

## Reverting to Stock

To cleanly remove `m7000_batt_guard`, Dropbear SSH, and restore stock charging & `/etc/config/product`:
```bash
./tools/uninstall.sh
```
To also disable ADB on the next reboot (`usb_enum.enum.mode='user'`):
```bash
./tools/uninstall.sh --lock-adb
```

---

## Can the M7000 Run Completely Without a Battery?

**Yes for Linux/Wi-Fi/Web-UI — with one electrical caveat for LTE transmit bursts:**
- Sending `oem factory` makes U-Boot skip off-charge shutdown even with no battery installed.
- Stopping `/usr/bin/state_ctrl` (which otherwise shuts down on open-NTC `temp=-100°C`) allows OpenWrt, Wi-Fi (`wlan0`), DHCP, and `lighttpd` to boot and run stably on USB power alone (`VOLTAGE_NOW=0`).
- **However**, when a SIM card attaches and begins LTE data transmission, millisecond PA current spikes (~1.5–2 A) cause an undervoltage brownout reset on a standard 500 mA USB 2.0 port without a buffer.
- **Best setups:**
  1. **Zero-solder 24/7 setup (recommended):** Keep a healthy battery installed as a spike buffer/mini-UPS with `m7000_batt_guard` enabled (3.75–3.88 V, charging paused).
  2. **100% battery-less hardware mod:** Add a low-ESR buffer capacitor (2200–4700 µF / 6.3 V+) + 10 kΩ NTC resistor across the battery terminals (or a regulated 3.9 V step-down converter on a 2 A+ supply).

See [docs/HARDWARE.md](docs/HARDWARE.md) for the full technical breakdown, SGM41513 register map, and internal software findings.

---

## Credits & Legal

- Offline `Marvell_FBF` firmware container documentation and early-boot USB analysis build upon the excellent research in [PICKLERICK2005/M7000_RE](https://github.com/PICKLERICK2005/M7000_RE).
- This repository contains **only original scripts and documentation** — no proprietary TP-Link, Quectel, or ASR binaries are included. Dropbear is fetched directly from the official OpenWrt 21.02 release mirrors at install time.
- Licensed under the [MIT License](LICENSE).
