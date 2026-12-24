# SM-T810 (`gts210wifi`) 64-bit Linux 6.12 + Debian 13 — Handoff

## Verified Live State (2026-12-24, Slot B CI `51598232376` / commit `f3c375a`)
- **Bootloader & Loader:** `T810XXS2DTK2`, `kboot-t810.param` in `PARAM` (`mmcblk0p8`, first `0x700000` B, SHA-256 `4bac65809ae9f7dbfb6333c0c5ef322611dc0fb70abea3f7be28d673b5bde729`).
- **CACHE (`mmcblk0p20`) slots** (64 MiB each, header magic `T8K1`; write with `dd bs=512 seek=<sector>`):
  - **Slot A at sector `131072` (64 MiB), gen 1 SAFE, untouched:** `out-ci/kernel-v6/slot-a-t810-debian.img` (`6.12.114-t810+`, SHA-256 `7d248e355fdbfe9fa8e5e311b5fde045fe3eeb8f73224e84600e96559291e31d`). This is the fallback. Re-verified header `54 38 4b 31 01 00 00 00 01 ...` after v10 flash.
  - **Slot B at sector `262144` (128 MiB), gen 2 ACTIVE:** `out-ci/kernel-v10/slot-b-t810-debian.img` from CI run `51598232376` / commit `f3c375a`, SHA-256 `849fa0573e68ab9faa837e6b74373a5e2fd4e38452e3591ff9bb74afbdeb97e1` (readback matched); live `uname -a`: `Linux sm-t810 6.12.114-t810+ #1 SMP PREEMPT Thu Dec 24 13:57:55 UTC 2026 aarch64`. Live DTB SHA-256 `ebad4dfa501c7a2df526e04d1fdddf50044dc304c03a5db20ed8638995d4f46f` matches `out-ci/kernel-v10/exynos5433-gts210wifi-safe.dtb`.
  - `/run/t810/userdata/media/0/linux/modules.tar.gz` updated to v10 (`a49e64e34b2e6c4de80c779a8e6978910ca9fc30beeced006ebb31907ef825b0`); initramfs `.t810_v5` marker forces re-unpack on the first boot.
  - Note: an earlier mis-targeted 16 MB write sits inside the unused leading area of p20 (offset 256 KiB..17 MB); Slot A/B headers and boot verified unaffected.
- **Rootfs:** `/data/media/0/linux/debian-arm64.img` (4 GiB Debian 13 Trixie ARM64, 2.9G free, 2.7G RAM + 1.3G zram). Fresh rootfs CI build NOT yet exercised (`rootfs` job only runs via `workflow_dispatch` with `build_rootfs=true`). `alsa-ucm-conf` 1.2.14-1 was installed live with `dpkg -i` and persists in this rootfs image; it is also in `scripts/build_debian_rootfs.sh` `PKGS` for future rebuilds.
- **CPU/GPU scaling live:**
  - ASV log: `table version 8, groups fused: a57 7/7/7, a53 7/7/7, g3d 7/7/7; locks 0/0/0; ema 0/0; fused body bias 0, a57 limit 0`.
  - ABB/EMA: `G3D ABB 0x80000088`, `A57 body bias 0x80000088 -> 0x80000088`, `EMA 2 on cpus 4-7`.
  - A53 (`policy0`): 400..1200 MHz (8 OPPs), max 1.2 GHz. A57 (`policy4`): 800..1500 MHz (8 OPPs), `cpuinfo_max_freq=1500000`, `scaling_max_freq=1500000`, `schedutil`.
  - GPU devfreq (`soc@0-14ac0000.gpu`): 160..700 MHz, max 700 MHz, `simple_ondemand`. Cooling maps restored to 8-level set (`map-a57-1200`, `map-a57-900`, `map-a57-min`, ...).
  - Group-7 table applied with stock A57 NEON +25 mV at 800/900, no cold margin.
- **Soak test PASSED live (Group-7 Slot B, v8 kernel, 2026-12-24):** `stress-ng --cpu 8 --cpu-method matrixprod --timeout 120s` — 8/8 stressors passed, 0 failed, no new kernel errors. Peak atlas0 ~82 °C, apollo ~70 °C. `sm-t810-power` guard reached tier 3 (A53 600 / A57 800 / GPU 160) and relaxed back to tier 0 with full max frequencies. A57 `time_in_state` increased at 1.3/1.4/1.5 GHz.
- **Wi-Fi (`brcmfmac`) FIXED (commit `dffdaeb`, verified on v10 reboot):**
  - Root cause: initramfs `sed` stripped `macaddr=` from vendor NVRAM; `brcmfmac4358-pcie` firmware then halted early (`cur_etheraddr` timeout / `brcmf_fw_crashed`).
  - Fix: initramfs copies vendor `.txt` NVRAM unmodified to `/lib/firmware/brcm/` (SHA `386f98cdbc33906f91762224a7e4e8a6639a36bd115b32802f25f57ea8d58dc2`, `macaddr=00:90:4c:19:90:01`); udev `t810-wifi-addr` overrides interface MAC with stable generated `82:f9:3a:01:3b:0f` from eMMC CID after probe.
  - Live: `wlp1s0` appears ~5.5 s, firmware `BCM43562/3 wl0: Jul 5 2017 ... 7.112.300.14 (r707445) FWID 01-3242a45b`, NetworkManager 1.52.1 manages `wlp1s0`, scans nearby WPA2 networks; `clm_blob`/`txcap_blob` notices non-fatal.
  - MAC persistence fix (commit `5814b51`, baked into v10): `20-t810-wifi-mac.conf` uses `[device-t810-wifi]` (`match-device=driver:brcmfmac`, `wifi.scan-rand-mac-address=no`) + `[connection-t810-wifi]` (`wifi.cloned-mac-address=preserve`); `22-t810-wifi-powersave.conf` uses `wifi.powersave=2`. After v10 reboot MAC remains `82:f9:3a:01:3b:0f`, no NM warnings.
  - No saved Wi-Fi credentials/SSID exist; actual association/Internet not tested.
- **Audio FIXED (v10, commits `99fccac` + `f3c375a`):**
  - Root cause: `CONFIG_MFD_WM8998` is a bool depending on `MFD_ARIZONA`, which was `=m` in bnuuyloader `.config`; olddefconfig silently dropped `MFD_WM8998`, `SND_SOC_WM8998`, and the machine driver `CONFIG_SND_SOC_SAMSUNG_GTS210_WM1814`.
  - Fix: workflow now forces `MFD_ARIZONA=y`, `MFD_WM8998=y`, `SND_SOC_WM8998=m`, `SND_SOC_ARIZONA=m`, `SND_SOC_SAMSUNG_GTS210_WM1814=m`; initramfs marker `.t810_v5`; ALSA UCM2 profile added under `initramfs/ucm2/wm1814/` and installed to `/usr/share/alsa/ucm2/conf.d/wm1814/` on boot; `alsa-ucm-conf` added to rootfs packages. Local DTB sound node uses `samsung,model = "wm1814"` matching the UCM card name.
  - Verified live after reboot: `/proc/asound/cards` = `0 [wm1814]: wm1814 - wm1814`; `snd_soc_gts210_wm1814`, `snd_soc_wm8998`, `snd_soc_arizona` loaded; `arizona 24-001a: WM1814 revision B`; input `wm1814 Headset`.
  - WirePlumber/PipeWire 1.4.2 auto-selects UCM HiFi profile: default sink `alsa_output.platform-sound.HiFi__Speaker__sink` (`device.profile.name = "HiFi: Speaker: sink"`, `api.alsa.open.ucm = "true"`), default source `Built-in Audio Main microphone`. UCM enables `SPK Switch` and `Speaker Digital Switch` on,on automatically.
  - `speaker-test -D hw:0,0 -t sine -f 1000 -c 2 -l 1` rc=0; `arecord -D hw:0,0 -f S16_LE -r 48000 -c 2 -d 1` captured 192044-byte WAV rc=0; `pw-play` 1 s 440 Hz tone to UCM sink rc=0; `sm-t810-power volume set 100` / `get` returns `100%`.
  - Benign codec chatter in dmesg: `Spurious HPDET IRQ`, `Mixer dropped sample`, `ASRC underclocked` (no functional failure).
- **`sm-t810-power`:** installed at `/usr/local/bin/sm-t810-power`, systemd service active; `/run/sm-t810-power/state` = `ac 41000 0 1200000 1500000 700000000`, profile `ac`, guard tier 0. Brightness 75%, volume 100%, keyboard toggle available. Udev grants `video` group write access to backlight.
- **LXQt/labwc:** greetd + seatd active, `labwc`, `lxqt-panel`, `pcmanfm-qt --desktop` running as user `tablet` at scale 1.5 on DSI-1; `systemctl --failed` empty; `KBOOT: up` persistent.
- **Working peripherals:** USB RNDIS SSH (`172.16.42.1/24`, key `scratch/t810_id_ed25519`), display 2048x1536 AMOLED (`ana38401-bl`), panfrost GPU, Bluetooth `hci0` BCM4358A3, sensors, fuel gauge, WM1814 audio (speaker/headphones/mic UCM).

## Next Steps
1. Optional: run fresh rootfs CI build (`gh workflow run ... -f build_rootfs=true`) to verify updated Debian package list/config (now including `alsa-ucm-conf` + UCM files); confirm new rootfs boots with LXQt, `sm-t810-power`, and WM1814 audio UCM.
2. Optional: provide Wi-Fi SSID/password to create a saved NetworkManager connection and verify real association/Internet.
3. Optional: clean stray bytes in unused leading area of CACHE p20 (256 KiB..17 MB) without touching Slot A/B headers.
