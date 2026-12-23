# SM-T810 (`gts210wifi`) 64-bit Linux 6.12 + Debian 13 — Handoff

## Verified State (2026-12-23)
- **Bootloader:** `T810XXS2DTK2` (`S-Boot 4.0`, `Nov 10 2020 03:17:43`) live & backed up in `backups/dtk2/` (original `DRB1` in `backups/original/`).
- **Loader in `PARAM` (`mmcblk0p8`, first `0x700000` bytes):** `kboot-t810.param` — SHA-256 `4bac65809ae9f7dbfb6333c0c5ef322611dc0fb70abea3f7be28d673b5bde729` (27/27 `kboot_cases.py` PASS, verified on real SM-T810!).
- **Physical 64-bit boot:** **SUCCEEDED** on real SM-T810 (`Linux 6.12.114`, all 8 cores, `ANA38401` 9.7" 2048x1536 panel, Synaptics `s5807` touch, `SM5703` fuel-gauge/charger, eMMC HS200, `debian-arm64.img` + `greetd` login screen rendered!).
- **Real Hardware ASV Silicon Fuses** (captured from S-Boot via `backups/logs/boot1/last_kmsg.txt`):
  - `IDS_EGL: 0x3f`, `Group-Fuse: 0x1`, `ASV Table Ver 8`
  - `ATLAS (A57): 7` | `APOLLO (A53): 7` | `G3D (GPU): 7` | `MIF: 7` | `INT: 4` | `CAM0_DISP: 4`
  - Currently running with `exynos5433_asv.safe=1` (safe 1.2 GHz CPU / 160 MHz GPU at boot voltages).
- **Vendor firmware staged on tablet:** `/data/media/0/linux/vendor-firmware/` (`brcmfmac4358-pcie.bin`, `nvram_net.txt`, `BCM4358A3.hcd`, `s5p-mfc-v8.fw`) — auto-copied into `/lib/firmware/` by updated `initramfs/init`.
- **Rootfs on tablet:** `/data/media/0/linux/debian-arm64.img` (4 GiB Debian 13 Trixie ARM64, SHA-256 `42f7ca4ebe832d73837c0852b43a8e0c1c58ccf32f5f9f4edbb4d355389182bb`). User: `tablet` / Password: `tablet`.
- **GitHub Actions:** `https://github.com/sh211225-glitch/A-Linux-For-SM-T810/actions` — now configured to build **kernel-only (~4 min)** unless `build_rootfs=true` is manually triggered!

## Next Steps (for fresh chat / after `/compact`)
1. Download latest `t810-kernel-arm64.zip` (only 16 MB, includes `initramfs/init` v2: **75% brightness**, **Windows MSFT100 USB RNDIS `ssh tablet@172.16.42.1`**, early `KBOOT: up`, auto-copy vendor firmware, `labwc` + `waybar` + `wvkbd-mobintl` + `foot`).
2. Extract to `out-ci/kernel-v3/`, flash `slot-a-t810-debian.img` to `CACHE` Slot A (`/dev/block/mmcblk0p20`, `bs=512 seek=131072 conv=fsync`) with SHA-256 read-back verify, and boot into Debian 13!
3. Connect via **`ssh tablet@172.16.42.1`** (password `tablet`) or on-screen `foot` + `wvkbd` → connect Wi-Fi with `nmtui` → verify `brcmfmac` + `panfrost` (`kmscube` / `glxinfo`).
4. Install **LXQt Wayland + `labwc`** (`sudo apt install lxqt-wayland-session lxqt-panel lxqt-runner pcmanfm-qt qterminal featherpad`).
5. Build **`sm-t810-power`** + **ASV Group 7 undervolt / full-GHz OPP table** (testing step-by-step from `safe=1` -> A53 1.3 GHz / A57 1.5–1.9 GHz / GPU 420–700 MHz with thermal throttling + soak test, never undervolting below chip stability!).
