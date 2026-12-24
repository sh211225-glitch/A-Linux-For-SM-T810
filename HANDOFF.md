# SM-T810 (`gts210wifi`) 64-bit Linux 6.12 + Debian 13 — Handoff

## Verified Live State (2026-12-24, commit `7e26b0e`, CI run `51448439002`)
- **Bootloader & Loader:** `T810XXS2DTK2`, `kboot-t810.param` in `PARAM` (`mmcblk0p8`, first `0x700000` B, SHA-256 `4bac65809ae9f7dbfb6333c0c5ef322611dc0fb70abea3f7be28d673b5bde729`).
- **CACHE (`mmcblk0p20`) slots** (64 MiB each, header magic `T8K1`; write with `dd bs=512 seek=<sector>`):
  - **Slot A at sector `131072` (64 MiB), gen 1 SAFE, untouched:** `out-ci/kernel-v6/slot-a-t810-debian.img` (`6.12.114-t810+`, SHA-256 `7d248e355fdbfe9fa8e5e311b5fde045fe3eeb8f73224e84600e96559291e31d`). This is the fallback.
  - **Slot B at sector `262144` (128 MiB), gen 2 ACTIVE:** `out-ci/kernel-v8/slot-b-t810-debian.img` from CI run `51448439002` / commit `7e26b0e`, SHA-256 `38f2aaaf9eee9db65c0d7bbd2e04c492345c9ee7fd8e1257cee8f16931c14531`; live `uname -a`: `Linux sm-t810 6.12.114-t810+ #1 SMP PREEMPT Wed Dec 23 23:12:05 UTC 2026 aarch64`. Live DTB `/sys/firmware/fdt` SHA-256 `ebad4dfa501c7a2df526e04d1fdddf50044dc304c03a5db20ed8638995d4f46f` matches `out-ci/kernel-v8/exynos5433-gts210wifi-safe.dtb`.
  - Slot B image built by CI after removing the `exynos5433-gts210wifi-stage1.dtsi` include from `arch/arm64/boot/dts/exynos/exynos5433-gts210wifi.dts` (stage 1 was deleting A57 1.3/1.4/1.5 GHz OPPs and 8-level cooling maps).
- **Rootfs:** `/data/media/0/linux/debian-arm64.img` (4 GiB Debian 13 Trixie ARM64, 2.9G free, 2.7G RAM + 1.3G zram). Fresh rootfs CI build NOT yet exercised (`rootfs` job only runs via `workflow_dispatch` with `build_rootfs=true`).
- **CPU/GPU scaling live:**
  - ASV log: `table version 8, groups fused: a57 7/7/7, a53 7/7/7, g3d 7/7/7; locks 0/0/0; ema 0/0; fused body bias 0, a57 limit 0`.
  - ABB/EMA: `G3D ABB 0x80000088`, `A57 body bias 0x80000088 -> 0x80000088`, `EMA 2 on cpus 4-7`.
  - A53 (`policy0`): 400..1200 MHz (8 OPPs), max 1.2 GHz. A57 (`policy4`): `scaling_available_frequencies=800000 900000 1000000 1100000 1200000 1300000 1400000 1500000`, `cpuinfo_max_freq=1500000`, `scaling_max_freq=1500000`, `schedutil`.
  - GPU devfreq (`soc@0-14ac0000.gpu`): 160..700 MHz, max 700 MHz, `simple_ondemand`. Cooling maps restored to 8-level set (`map-a57-1200`, `map-a57-900`, `map-a57-min`, ...).
  - Group-7 table applied with stock A57 NEON +25 mV at 800/900, no cold margin; soak test with `stress-ng` + TMU monitoring still pending.
- **`sm-t810-power`:** installed at `/usr/local/bin/sm-t810-power`, systemd service active; `/run/sm-t810-power/state` = `ac 39000 0 1200000 1500000 700000000`, profile `ac`, guard tier 0 (~40 °C). Brightness 75%, volume 100%, keyboard stopped toggle available. Udev grants `video` group write access to backlight.
- **LXQt/labwc:** greetd + seatd active, `labwc`, `lxqt-panel`, `pcmanfm-qt --desktop` running as user `tablet` at scale 1.5 on DSI-1; `systemctl --failed` empty; `KBOOT: up` persistent.
- **Working peripherals:** USB RNDIS SSH (`172.16.42.1/24`, key `scratch/t810_id_ed25519`), display 2048x1536 AMOLED (`ana38401-bl`), panfrost GPU, Bluetooth `hci0` BCM4358A3, sensors, fuel gauge.
- **Wi-Fi (`brcmfmac`) BROKEN after reboot:** no `wlp1s0`; at ~5-7 s `brcmf_pcie_setup: Dongle setup failed` / `RTE (PCIE-MSG_BUF) 7.112.300.14 (r707445) on BCM43562 r3` / `brcmf_fw_crashed: Firmware has halted or crashed`; manual `rmmod`/`modprobe` and PCI unbind/bind retry reproduced the timeout/crash. One earlier boot (2026-12-23 21:07:21) had a successful reload producing `wlp1s0`; cause not recovered.
  - `/lib/firmware/brcm/brcmfmac4358-pcie.bin` SHA-256 `f04d8fdc0a0a301ccbbf543a2b470108c64ee341360f3450ed4fa9bbee04337c`; rootfs `.txt` NVRAM SHA-256 `81ac6ab1...` (macaddr stripped); vendor originals in `/run/t810/userdata/media/0/linux/vendor-firmware/brcm/` SHA-256 `386f98cd...` (both txt files, `macaddr=00:90:4c:19:90:01`).
- **Audio:** no soundcard (`Dummy Output`); `sm-t810-power` volume get/set works against user `tablet`'s PipeWire/Pulse bus but real audio output unavailable.

## Next Steps
1. **Wi-Fi:** recover/reproduce the successful firmware load path. Compare rootfs `/lib/firmware/brcm` NVRAM/firmware copy with vendor originals (macaddr + sromrev board files), consider restoring unstripped vendor `.txt` NVRAM (and check `.clm_blob`/`txcap_blob` notices), PCIe power/reset sequencing, or initramfs sync order; test reload and confirm `wlp1s0` + NetworkManager.
2. **Soak test Group-7 Slot B:** run `stress-ng` CPU/GPU load with TMU monitoring (atlas/apollo temperatures, guard tiers, throttling); add cold/soak margin only if required. Keep Slot A gen1 safe untouched.
3. **Fresh rootfs CI build:** `workflow_dispatch` with `build_rootfs=true` to verify updated Debian package list/config; confirm new rootfs boots with LXQt and `sm-t810-power` advertised.
4. Optional: clean stray image bytes accidentally written inside unused leading area of CACHE p20 (256 KiB..17 MB); slots at 64 MiB/128 MiB verified unaffected, but do not touch Slot A.
