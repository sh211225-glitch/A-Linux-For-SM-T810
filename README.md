# A Linux For SM-T810

64-bit mainline **Linux 6.12.114 (AArch64)** + **Debian 13 (Trixie) ARM64 Wayland (`labwc` + Panfrost)** for the **Samsung Galaxy Tab S2 9.7 Wi-Fi (`SM-T810` / `gts210wifi`)**.

Built on top of:
- [`BruninTech/bnuuyloader-t810`](https://github.com/BruninTech/bnuuyloader-t810) (`T810XXS2DTK2` bootloader exploit via CVE-2026-21155, `kboot-t810` loader, 18 SM-T810 ARM64 kernel patches)
- [`BruninTech/omarchy-tab-s2-t810`](https://github.com/BruninTech/omarchy-tab-s2-t810) (`gts210wifi` device tree & hardware patches)
- [`elkir0/bnuuyloader`](https://github.com/elkir0/bnuuyloader) (original SM-T715 Exynos 5433 64-bit port)

## What GitHub Actions builds
1. **`t810-kernel-arm64`**:
   - Uncompressed AArch64 `Image` (Linux 6.12.114, `exynos5433_asv.safe=1` safe 1.2 GHz boot first)
   - `exynos5433-gts210wifi-safe.dtb` (with `dts/bootargs-t810-debian-safe.dts` overlay)
   - Embedded ARM64 busybox initramfs (`initramfs/init`)
   - `modules.tar.xz`
   - Ready-to-flash **`slot-a-t810-debian.img`** (`T8K1` format for `CACHE` partition)
2. **`t810-debian-rootfs`**:
   - `debian-arm64.img.zst` (Debian 13 Trixie ARM64, `labwc` Wayland, `foot`, `waybar`, `fuzzel`, `wvkbd`, Mesa/Panfrost, `earlyoom`, `zram-tools`, `openssh-server`, `network-manager`)
   - Pre-installed services:
     - `t810-kboot-mark.service` (writes `<3>KBOOT: up` to `/dev/kmsg` for `kboot-t810`'s 2-boot ledger)
     - `t810-usb-rndis.service` (USB RNDIS network `172.16.42.1/24` + `udhcpd` for instant SSH)
     - `RuntimeWatchdogSec=60s` (feeds `/dev/watchdog` automatically)
   - Default user: `tablet` / password: `tablet` (sudo NOPASSWD, SSH enabled).

## Safety note
Never commit device-specific dumps (`mmcblk0boot0.bin`, `param.bin`, `efs.bin`). They are excluded via `.gitignore`.
