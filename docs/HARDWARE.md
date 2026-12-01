# TP-Link M7000 V3 Hardware & Firmware Notes

Technical findings verified live on a **TP-Link M7000 (EU) V3.0** (Micro-USB, `board_type=asr1803e`, firmware `3.0.1 Build 240326 Rel.5n`).

---

## 1. Platform Architecture

| Component | Details |
| --- | --- |
| **Application Processor** | ASR Microelectronics **ASR1803** (Single-core ARM Cortex-A7, ARMv7l `armhf`, 312–1248 MHz, NEON/VFPv4) |
| **Cellular Coprocessor** | **Quectel EC200A-ELAA** (RTOS CP firmware `EC200AELAAR02A06M1G`, bridged via `mrvlpipe` / `ccinet0..7`) |
| **PMIC** | ASR **PM802** (`i2c-2` @ `0x30`) |
| **Battery Charger IC** | SG Micro **SGM41513** (`i2c-0` @ `0x1a`, `/CE` on `gpio-120`, IRQ on `gpio-123`) |
| **Wi-Fi** | Realtek **RTL8192ES** (`rtl8192es.ko`, 2.4 GHz 802.11b/g/n) |
| **Flash** | 128 MB NAND with A/B slots (`u-boot-a/b`, `kernel-a/b`, `rootfs-a/b`, `cpimage-a/b`, `rootfs_data` UBIFS overlay) |
| **OS** | OpenWrt 21.02-SNAPSHOT (`r0-646debe`, `mmp/asr1803`), Linux `5.4.195`, musl libc |

---

## 2. USB Enumeration & Boot Sequence

When connected to USB while powered off:
1. **`2ecc:3001`** (`ASR NEZHAS`, ~2.0s) — Primary ROM / download stage.
2. **`2ecc:4e11`** (`ASRMicro Openwrt`, interface `FF/42/03`, EP OUT `0x02` / EP IN `0x81`, ~2.6s) — **U-Boot Fastboot gadget**.
   - Standard `getvar:*` commands return `FAILinvalid command`.
   - The `oem` dispatcher accepts **`oem factory`**, returning `OKAY`, skipping U-Boot's off-charge power-down (`oem factory is set, skip off charge!`), and appending **`tplink.fm=1`** to the Linux kernel command line.

During Linux boot with `tplink.fm=1`:
- `/etc/init.d/check_device_code` runs `check_oem_factory()`, setting:
  ```sh
  uci set usb_enum.enum.mode="debug"
  uci set usb_enum.enum.debug_pid="9025"
  uci commit usb_enum
  ```
- `/etc/init.d/adbd` (`START=30`) starts `/usr/bin/adbd` as `uid=0(root)` whenever `usb_enum.enum.mode != "user"`.
- USB exposes (`35bc:0000` / `debug_pid=9025`):
  - Interface 0–1: RNDIS Ethernet (`usbnet0`)
  - Interface 2: Marvell DIAG (`ttyUSB0`)
  - Interface 3 & 4: Quectel AT command ports (`ttyUSB1`, `ttyUSB2`)
  - Interface 5: ADB (`FF/42/01`)

---

## 3. SGM41513 Charger Register Map (`i2c-0`, `0x1a`)

The **SGM41513** is an I²C-controlled NVDC power-path switching charger. Because its internal buck converter generates `VSYS` directly from USB `VBUS` separately from the battery charging FET (`BATFET`), disabling charging lets the router run cleanly from USB while the battery remains connected only for supplement-mode load spikes.

| Reg | Stock Value | Field | Meaning / Mod Value |
| --- | --- | --- | --- |
| `0x00` | `0x09` | `IINDPM[4:0]` | Input current limit: `100 mA + n * 100 mA` (`0x09` = `1000 mA`) |
| `0x01` | `0x1a` | `CHG_CONFIG` (bit 4) | `1` = charge enabled (`0x1a`), **`0` = charge disabled (`0x0a`)** |
| `0x04` | `0x78` | `VREG[4:0]` (bits 7:3) | Stock `0x78` (`n=15`) = **4.352 V**; Mod **`0x08`** (`n=1`) = **3.888 V** (`3.856 V + n * 32 mV`) |
| `0x05` | `0x8f` | `WATCHDOG[5:4]` | `00` = I²C watchdog disabled (register writes persist) |
| `0x08` | `0x34` / `0x24` | `CHRG_STAT[4:3]`, `PG_STAT[2]` | `CHRG_STAT`: `00`=Not Charging, `10`=Fast Charging, `11`=Done; `PG_STAT=1` = USB Power Good |

---

## 4. Battery & Shutdown Software Logic

In `/etc/config/product`:
```text
config feature 'charge'
	option power_bank_detect_support '0'
	option battery_capacity '0'
	option shutdown_no_battery_support '1'
	option battery_always_good '0'
```

- `/usr/bin/charge` (`START=61`) polls `/sys/class/power_supply/battery/{voltage_now,temp,current_now}` and writes battery state into UCI (`battery.battery_mgr.*`).
- `/usr/bin/state_ctrl` (`START=69`) monitors `shutdown_no_battery_support`, temperature bounds, and low-voltage thresholds, invoking `/usr/bin/shutdown_normal.sh normal` (`poweroff`) on fault.
- With no battery inserted, the open NTC thermistor reads `-88°C` to `-100°C`, which triggers `state_ctrl`'s low-temperature shutdown unless `state_ctrl` is stopped or a ~10 kΩ resistor is connected between the middle battery terminal (`T/NTC`) and `GND (-)`.

---

## 5. No-Battery Operation & Hardware Mod Notes

Experimental results with the battery physically removed (on a standard PC USB 2.0 EHCI port):
- **Boot & Linux / Wi-Fi / Web-UI:** Boots cleanly via `oem factory` + stopping `state_ctrl` + `REG01=0x0a`. Stays completely stable (`VOLTAGE_NOW=0`, SoC ~23 °C, coil whine disappears once `CHG_CONFIG=0`).
- **4G LTE with SIM card:** Successfully initializes the Quectel EC200A-ELAA, registers on 4G LTE (Band 20, RSRP -77 dBm), and syncs NITZ time — then experiences an undervoltage brownout reset when the LTE PA fires a full transmit burst without a local energy buffer.

For a **100% battery-less hardware mod**:
1. Connect a **low-ESR electrolytic capacitor** (e.g. `2200–4700 µF`, `6.3 V` or `10 V`) across the battery `+` and `-` terminals — or power the battery terminals directly via a **regulated 3.9 V DC-DC buck converter** fed from a 5 V / 2 A+ supply (never connect raw 5 V directly to battery terminals, and do not plug Micro-USB in simultaneously if back-feeding the battery terminals).
2. Connect a **10 kΩ resistor** between the middle terminal (`NTC`) and `-` (`GND`) to emulate a ~25 °C battery thermistor so both U-Boot and `state_ctrl` see a healthy temperature reading.
