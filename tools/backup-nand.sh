#!/usr/bin/env bash
# Read-only full NAND flash backup (mtd0..mtdN) over ADB.
# WARNING: Backups contain your unique IMEI, MAC, and RF calibration data!
# NEVER share or commit the backup directory.
set -euo pipefail

OUT_DIR="${1:-./backup/$(date +%Y%m%d_%H%M%S)}"
command -v adb >/dev/null || { echo "Error: 'adb' not found in PATH." >&2; exit 1; }
adb devices | grep -q $'\tdevice$' || { echo "Error: No M7000 detected via ADB." >&2; exit 1; }

mkdir -p "$OUT_DIR"
adb shell "cat /proc/mtd" | tr -d '\r' > "$OUT_DIR/proc_mtd.txt"
echo "[*] Saving NAND partitions into $OUT_DIR..."

while read -r dev size erasesize name_quoted; do
    [[ "$dev" == mtd*: ]] || continue
    mtd="${dev%:}"
    name="${name_quoted//\"/}"
    out="$OUT_DIR/${mtd}_${name}.bin"
    echo "    -> Dumping /dev/${mtd}ro (${name}, size=0x${size})..."
    adb exec-out "cat /dev/${mtd}ro" > "$out"
done < "$OUT_DIR/proc_mtd.txt"

sha256sum "$OUT_DIR"/*.bin > "$OUT_DIR/SHA256SUMS"
echo "[+] Full NAND backup complete: $OUT_DIR"
echo "[!] Keep this folder private — it contains your IMEI, MAC, and RF calibration."
