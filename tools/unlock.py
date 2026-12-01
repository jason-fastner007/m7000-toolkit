#!/usr/bin/env python3
"""
TP-Link M7000 (V3 / ASR1803) Zero-Solder Root Unlock Utility.

Listens for the brief (~2.6s) U-Boot Fastboot window (USB 2ecc:4e11,
"ASRMicro Openwrt") that appears when the powered-off M7000 is connected
to USB, sends `oem factory` to append `tplink.fm=1` to the kernel cmdline,
and waits for root ADB (`adbd`) to come online.

Requirements:
  - Linux with libusb-1.0 installed (no third-party Python packages needed)
  - Android `adb` in PATH
  - USB uaccess permissions for Fastboot/ADB (standard on modern Linux via systemd udev)
"""

import argparse
import ctypes
import shutil
import subprocess
import sys
import time

FASTBOOT_VID = 0x2ECC
FASTBOOT_PID = 0x4E11
EP_OUT = 0x02
EP_IN = 0x81


def load_libusb():
    for name in ("libusb-1.0.so.0", "libusb-1.0.so", "libusb-1.0.dylib"):
        try:
            lib = ctypes.CDLL(name)
            break
        except OSError:
            continue
    else:
        print("Error: could not load libusb-1.0. Please install libusb.", file=sys.stderr)
        sys.exit(1)

    lib.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
    lib.libusb_open_device_with_vid_pid.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint16]
    lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
    lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lib.libusb_bulk_transfer.argtypes = [
        ctypes.c_void_p,
        ctypes.c_ubyte,
        ctypes.c_char_p,
        ctypes.c_int,
        ctypes.POINTER(ctypes.c_int),
        ctypes.c_uint,
    ]
    lib.libusb_close.argtypes = [ctypes.c_void_p]
    lib.libusb_exit.argtypes = [ctypes.c_void_p]
    return lib


def send_oem_factory(timeout_s: int) -> bool:
    lib = load_libusb()
    ctx = ctypes.c_void_p()
    if lib.libusb_init(ctypes.byref(ctx)) != 0:
        print("Error: libusb_init failed.", file=sys.stderr)
        return False

    print(f"[*] Listening up to {timeout_s}s for M7000 U-Boot Fastboot (2ecc:4e11)...")
    print("    -> Power off the M7000, unplug USB, and plug it back in now.")
    t0 = time.time()
    dev = None
    try:
        while time.time() - t0 < timeout_s:
            dev = lib.libusb_open_device_with_vid_pid(ctx, FASTBOOT_VID, FASTBOOT_PID)
            if dev:
                print(f"[+] Caught 2ecc:4e11 at t={time.time() - t0:.2f}s!")
                break
            time.sleep(0.02)

        if not dev:
            print("[-] Timeout: 2ecc:4e11 did not appear (or USB permission denied).")
            return False

        rc = lib.libusb_claim_interface(dev, 0)
        if rc != 0:
            print(f"[-] libusb_claim_interface(0) failed with rc={rc}.")
            return False

        cmd = b"oem factory"
        buf = ctypes.create_string_buffer(cmd)
        transferred = ctypes.c_int(0)
        wrc = lib.libusb_bulk_transfer(dev, EP_OUT, buf, len(cmd), ctypes.byref(transferred), 1000)
        print(f"[*] Sent 'oem factory' (rc={wrc}, bytes={transferred.value})")

        ok = False
        for _ in range(10):
            rbuf = ctypes.create_string_buffer(512)
            rtrans = ctypes.c_int(0)
            rrc = lib.libusb_bulk_transfer(dev, EP_IN, rbuf, 512, ctypes.byref(rtrans), 1500)
            if rrc == 0 and rtrans.value > 0:
                reply = rbuf.raw[: rtrans.value].decode(errors="replace")
                print(f"[<] Bootloader reply: {reply!r}")
                if reply.startswith("OKAY"):
                    ok = True
                    break
                if reply.startswith("FAIL"):
                    break
            else:
                break

        lib.libusb_release_interface(dev, 0)
        return ok
    finally:
        if dev:
            lib.libusb_close(dev)
        lib.libusb_exit(ctx)


def wait_for_adb(wait_s: int) -> bool:
    if not shutil.which("adb"):
        print("[!] 'adb' not found in PATH. Install android-tools to open a root shell.")
        return False

    print(f"[*] Waiting up to {wait_s}s for Linux + root ADB to come online...")
    for i in range(wait_s * 2):
        time.sleep(0.5)
        out = subprocess.run(["adb", "devices"], capture_output=True, text=True).stdout
        if "\tdevice" in out:
            print(f"[+] ADB online at +{(i + 1) * 0.5:.1f}s!")
            res = subprocess.run(
                ["adb", "shell", "id; uname -a; uci get product.info.product_type 2>/dev/null"],
                capture_output=True,
                text=True,
            )
            print(res.stdout.strip())
            return True

    print("[-] ADB did not come online within the timeout.")
    return False


def main():
    parser = argparse.ArgumentParser(description="Unlock root ADB on TP-Link M7000 V3 (ASR1803)")
    parser.add_argument("--timeout", type=int, default=120, help="Seconds to wait for Fastboot (default: 120)")
    parser.add_argument("--adb-wait", type=int, default=45, help="Seconds to wait for ADB after unlock (default: 45)")
    parser.add_argument("--no-adb-wait", action="store_true", help="Exit right after sending 'oem factory'")
    args = parser.parse_args()

    if not send_oem_factory(args.timeout):
        sys.exit(1)

    if not args.no_adb_wait:
        if not wait_for_adb(args.adb_wait):
            sys.exit(1)

    print("\n[+] Done! Root ADB is enabled (usb_enum.enum.mode='debug' persists across reboots).")
    print("    Run: adb shell")


if __name__ == "__main__":
    main()
