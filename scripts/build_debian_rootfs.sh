#!/usr/bin/env bash
set -euo pipefail

MODULES_TAR="${1:?usage: build_debian_rootfs.sh <modules.tar.xz> <kernel.release> <out_dir>}"
KERNEL_RELEASE="$(tr -d '\r\n' < "${2:?}")"
OUT_DIR="${3:?}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$OUT_DIR"

IMG="$OUT_DIR/debian-arm64.img"
MNT="/mnt/t810-rootfs"
IMG_SIZE_MB=24576

echo ">>> Creating ${IMG_SIZE_MB} MiB ext4 image: $IMG"
truncate -s "${IMG_SIZE_MB}M" "$IMG"
mkfs.ext4 -F -L debian-t810 "$IMG"

mkdir -p "$MNT"
mount -o loop "$IMG" "$MNT"
cleanup() {
    set +e
    umount "$MNT/dev/pts" 2>/dev/null || true
    umount "$MNT/dev" 2>/dev/null || true
    umount "$MNT/proc" 2>/dev/null || true
    umount "$MNT/sys" 2>/dev/null || true
    umount "$MNT" 2>/dev/null || true
}
trap cleanup EXIT

PKGS="systemd,systemd-sysv,udev,dbus,sudo,locales,keyboard-configuration,console-data,device-tree-compiler,openssh-server,network-manager,wpasupplicant,bluez,zram-tools,earlyoom,ca-certificates,curl,nano,htop,iproute2,iputils-ping,kmod,udhcpd,wireless-regdb,seatd,greetd,gtkgreet,fonts-dejavu-core,labwc,lxqt-session,lxqt-panel,lxqt-config,lxqt-runner,lxqt-policykit,lxqt-powermanagement,liblxqt-backlight-helper,lxqt-qtplugin,lxqt-sudo,lxqt-themes,lxqt-system-theme,lxqt-menu-data,pcmanfm-qt,qterminal,featherpad,pavucontrol-qt,mpv,yt-dlp,qt6-wayland,qt6-svg-plugins,adwaita-icon-theme-legacy,waybar,foot,fuzzel,wvkbd,swayidle,wlopm,wlr-randr,wl-clipboard,stress-ng,libgl1-mesa-dri,libegl-mesa0,libgles2,libgl1,mesa-utils,kmscube,pipewire,pipewire-pulse,wireplumber,alsa-utils,alsa-ucm-conf,brightnessctl,nm-tray,blueman,python3,python3-evdev,lxqt-panel-l10n,lxqt-session-l10n,lxqt-config-l10n,lxqt-runner-l10n,lxqt-powermanagement-l10n,lxqt-policykit-l10n,lxqt-sudo-l10n,pcmanfm-qt-l10n,qterminal-l10n,featherpad-l10n,pavucontrol-qt-l10n,firefox-esr-l10n-tr"

echo ">>> Running mmdebstrap for Debian 13 (Trixie) arm64"
mmdebstrap --arch=arm64 --variant=minbase \
    --keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
    --include="$PKGS" \
    trixie "$MNT" http://deb.debian.org/debian

echo ">>> Unpacking kernel modules ($KERNEL_RELEASE)"
tar -xJf "$MODULES_TAR" -C "$MNT"
mount --bind /dev "$MNT/dev"
mount --bind /dev/pts "$MNT/dev/pts"
mount --bind /proc "$MNT/proc"
mount --bind /sys "$MNT/sys"

echo "sm-t810" > "$MNT/etc/hostname"
cat > "$MNT/etc/hosts" <<'EOF'
127.0.0.1 localhost sm-t810
127.0.1.1 sm-t810
::1 localhost ip6-localhost ip6-loopback
EOF

cat > "$MNT/etc/fstab" <<'EOF'
# Root is mounted from USERDATA loop image by initramfs
/dev/loop0  /  ext4  rw,noatime,errors=remount-ro  0  1
EOF

# Systemd native watchdog feeder (takes over from kernel watchdog.open_timeout=120)
mkdir -p "$MNT/etc/systemd/system.conf.d"
cat > "$MNT/etc/systemd/system.conf.d/t810-watchdog.conf" <<'EOF'
[Manager]
RuntimeWatchdogSec=10s
RebootWatchdogSec=30s
DefaultTimeoutStopSec=10s
EOF

# Disable hall-sensor lid suspend & idle suspend
mkdir -p "$MNT/etc/systemd/logind.conf.d"
cat > "$MNT/etc/systemd/logind.conf.d/90-t810-lid.conf" <<'EOF'
[Login]
HandleLidSwitch=ignore
HandleLidSwitchExternalPower=ignore
HandleLidSwitchDocked=ignore
IdleAction=ignore
EOF

# NetworkManager: leave USB RNDIS alone
mkdir -p "$MNT/etc/NetworkManager/conf.d"
cat > "$MNT/etc/NetworkManager/conf.d/10-usb-rndis-unmanaged.conf" <<'EOF'
[keyfile]
unmanaged-devices=interface-name:usb0;interface-name:rndis0;interface-name:ecm0
EOF

# kboot-t810 2-boot ledger marker script & cycle-free service
cat > "$MNT/usr/local/sbin/t810-kboot-mark" <<'EOF'
#!/bin/sh
set -u
if read -r level _ </proc/sys/kernel/printk 2>/dev/null; then
    case "$level" in
        '' | *[!0-9]*) ;;
        *) [ "$level" -lt 4 ] && echo "4 4 1 7" >/proc/sys/kernel/printk 2>/dev/null || true ;;
    esac
fi
printf '<3>KBOOT: up\n' > /dev/kmsg || exit 1
exit 0
EOF
chmod +x "$MNT/usr/local/sbin/t810-kboot-mark"

cat > "$MNT/etc/systemd/system/t810-kboot-mark.service" <<'EOF'
[Unit]
Description=Mark SM-T810 kboot-t810 boot as healthy in sec_log
Wants=ssh.service t810-usb-rndis.service
After=ssh.service t810-usb-rndis.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/t810-kboot-mark
RemainAfterExit=yes
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

# USB RNDIS network gadget (172.16.42.1/24 + udhcpd) for instant SSH
cat > "$MNT/usr/local/sbin/t810-usb-rndis" <<'EOF'
#!/bin/sh
set -e
mkdir -p /sys/kernel/config
mountpoint -q /sys/kernel/config || mount -t configfs none /sys/kernel/config
G=/sys/kernel/config/usb_gadget/g1
if [ ! -d "$G" ]; then
    mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" "$G/functions/rndis.usb0"
    echo 0x1d6b > "$G/idVendor"
    echo 0x0104 > "$G/idProduct"
    echo "sm-t810" > "$G/strings/0x409/serialnumber"
    echo "Samsung" > "$G/strings/0x409/manufacturer"
    echo "SM-T810 Debian" > "$G/strings/0x409/product"
    echo "RNDIS" > "$G/configs/c.1/strings/0x409/configuration"
    ln -s "$G/functions/rndis.usb0" "$G/configs/c.1/"
    UDC="$(ls /sys/class/udc 2>/dev/null | head -n 1)"
    [ -n "$UDC" ] && echo "$UDC" > "$G/UDC"
fi
sleep 1
if ip link show usb0 >/dev/null 2>&1; then
    ip addr replace 172.16.42.1/24 dev usb0
    ip link set usb0 up
    cat > /run/t810-udhcpd.conf <<'CONF'
start 172.16.42.2
end 172.16.42.10
interface usb0
opt router 172.16.42.1
opt subnet 255.255.255.0
opt lease 3600
CONF
    exec udhcpd -f /run/t810-udhcpd.conf
fi
EOF
chmod +x "$MNT/usr/local/sbin/t810-usb-rndis"

cat > "$MNT/etc/systemd/system/t810-usb-rndis.service" <<'EOF'
[Unit]
Description=SM-T810 USB RNDIS network gadget (172.16.42.1/24)
After=network-pre.target
Wants=network-pre.target

[Service]
Type=simple
ExecStart=/usr/local/sbin/t810-usb-rndis
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

# SSH: allow password login; root SSH login stays disabled
mkdir -p "$MNT/etc/ssh/sshd_config.d"
cat > "$MNT/etc/ssh/sshd_config.d/t810.conf" <<'EOF'
PasswordAuthentication yes
PermitRootLogin no
EOF

# greetd greeter (labwc + gtkgreet + wvkbd) and LXQt session on labwc (Wayland)
mkdir -p "$MNT/usr/local/bin" "$MNT/usr/local/lib" "$MNT/etc/greetd" \
    "$MNT/etc/t810-greeter" "$MNT/home/HknALT/.config/labwc"
if command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
    aarch64-linux-gnu-gcc -shared -fPIC -O2 -o "$MNT/usr/local/lib/t810-dmabuf-shim.so" "$SCRIPT_DIR/t810-dmabuf-shim.c" -ldl
else
    echo "WARNING: aarch64-linux-gnu-gcc not found; t810-dmabuf-shim.so not built" >&2
fi
cat > "$MNT/usr/local/bin/t810-lxqt-wayland" <<'EOF'
#!/bin/sh
export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=LXQt:labwc
export XDG_SESSION_DESKTOP=LXQt
export XDG_MENU_PREFIX=lxqt-
export QT_QPA_PLATFORM=wayland
export MOZ_ENABLE_WAYLAND=1
export MOZ_USE_XINPUT2=1
export GDK_BACKEND=wayland
export WLR_NO_HARDWARE_CURSORS=1
export LANG=tr_TR.UTF-8
export LC_ALL=tr_TR.UTF-8
export XKB_DEFAULT_LAYOUT=tr
export XKB_DEFAULT_MODEL=pc105
exec dbus-run-session labwc
EOF
chmod 755 "$MNT/usr/local/bin/t810-lxqt-wayland"
cat > "$MNT/usr/local/bin/labwc" <<'EOF'
#!/bin/sh
(
    WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
    export WAYLAND_DISPLAY
    i=0
    while [ ! -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] && [ "$i" -lt 50 ]; do
        sleep 0.1
        i=$((i + 1))
    done
    sleep 2
    nm-tray &
    blueman-applet &
) &
exec env LD_PRELOAD=/usr/local/lib/t810-dmabuf-shim.so /usr/bin/labwc "$@"
EOF
chmod 755 "$MNT/usr/local/bin/labwc"
install -m 755 "$SCRIPT_DIR/t810-greeter-session" "$MNT/usr/local/bin/t810-greeter-session"
install -m 755 "$SCRIPT_DIR/t810-greeter-client" "$MNT/usr/local/bin/t810-greeter-client"
install -m 644 "$SCRIPT_DIR/gtkgreet.css" "$MNT/etc/greetd/gtkgreet.css"
install -m 644 "$SCRIPT_DIR/labwc-rc.xml" "$MNT/etc/t810-greeter/rc.xml"

GREETER_USER=""
for u in _greetd greeter; do
    if grep -q "^$u:" "$MNT/etc/passwd"; then
        GREETER_USER="$u"
        break
    fi
done
if [ -z "$GREETER_USER" ]; then
    GREETER_USER=greeter
fi
cat > "$MNT/etc/greetd/environments" <<'EOF'
/usr/local/bin/t810-lxqt-wayland
EOF
chmod 644 "$MNT/etc/greetd/environments"
cat > "$MNT/etc/greetd/config.toml" <<EOF
[terminal]
vt = 1

[default_session]
command = "/usr/local/bin/t810-greeter-session"
user = "$GREETER_USER"
EOF
chmod 755 "$MNT/etc/greetd" "$MNT/etc/t810-greeter"

# Let tablet (video group) adjust backlight without root.
mkdir -p "$MNT/etc/udev/rules.d"
cat > "$MNT/etc/udev/rules.d/91-t810-backlight-perms.rules" <<'EOF'
ACTION=="add", SUBSYSTEM=="backlight", RUN+="/bin/sh -c 'chgrp video /sys/class/backlight/%k/brightness; chmod 0664 /sys/class/backlight/%k/brightness'"
EOF

# ALSA UCM2 profile for the WM1814 sound card (wm1814)
mkdir -p "$MNT/usr/share/alsa/ucm2/conf.d/wm1814"
cp -f "$SCRIPT_DIR/../initramfs/ucm2/wm1814/"* "$MNT/usr/share/alsa/ucm2/conf.d/wm1814/"
chmod 644 "$MNT/usr/share/alsa/ucm2/conf.d/wm1814/"*

# Auto-rotate with the LSM6DS3 accelerometer (wlr-randr, in-session) + touch mapping
mkdir -p "$MNT/etc/tmpfiles.d"
cat > "$MNT/etc/tmpfiles.d/t810-autorotate.conf" <<'EOF'
d /run/t810-autorotate 0777 root root -
EOF
install -m 755 "$SCRIPT_DIR/t810-autorotate" "$MNT/usr/local/bin/t810-autorotate"
install -m 644 "$SCRIPT_DIR/labwc-rc.xml" "$MNT/home/HknALT/.config/labwc/rc.xml"
install -m 755 "$SCRIPT_DIR/t810-touch-mouse" "$MNT/usr/local/bin/t810-touch-mouse"
install -m 644 "$SCRIPT_DIR/t810-touch-mouse.service" "$MNT/etc/systemd/system/t810-touch-mouse.service"
install -m 755 "$SCRIPT_DIR/t810-touch-gestures" "$MNT/usr/local/bin/t810-touch-gestures"
install -m 644 "$SCRIPT_DIR/t810-touch-gestures.service" "$MNT/etc/systemd/system/t810-touch-gestures.service"
install -m 755 "$SCRIPT_DIR/t810-yt" "$MNT/usr/local/bin/t810-yt"

mkdir -p "$MNT/etc/firefox-esr" "$MNT/etc/modules-load.d"
cat > "$MNT/etc/modules-load.d/t810-hw.conf" <<'EOF'
s5p-mfc
cs5032
EOF
cat > "$MNT/etc/firefox-esr/99-t810-power.js" <<'EOF'
// SM-T810 power & Mali-T760 (Midgard) Panfrost stability settings
pref("media.av1.enabled", false);
pref("media.mediasource.vp9.enabled", false);
pref("media.webm.enabled", false);
pref("gfx.webrender.all", true);
pref("gfx.webrender.compositor", false);
pref("gfx.webrender.compositor.force-enabled", false);
pref("gfx.webrender.allow-partial-present-buffer-age", false);
pref("gfx.webrender.max-partial-present-rects", 0);
pref("ui.systemUsesDarkTheme", 1);
pref("layout.css.prefers-color-scheme.content-override", 0);
pref("apz.gtk.kinetic_scroll.enabled", true);
pref("dom.w3c_touch_events.enabled", 1);
pref("toolkit.cosmeticAnimations.enabled", false);
EOF

# Power/thermal/brightness/audio/keyboard helper + daemon + control panel
install -m 755 "$SCRIPT_DIR/sm-t810-power" "$MNT/usr/local/bin/sm-t810-power"
install -m 755 "$SCRIPT_DIR/t810-apply-config" "$MNT/usr/local/bin/t810-apply-config"
install -m 755 "$SCRIPT_DIR/t810-screen-idle" "$MNT/usr/local/bin/t810-screen-idle"
install -m 755 "$SCRIPT_DIR/t810-control" "$MNT/usr/local/bin/t810-control"
cat > "$MNT/etc/sm-t810-power.conf" <<'EOF'
PROFILE_MODE="auto"
THERMAL_PROFILE="balanced"
CPU_GOVERNOR="schedutil"
AC_A53_MAX=1300000
AC_A57_MAX=1700000
AC_GPU_MAX=700000000
BAT_A53_MAX=1000000
BAT_A57_MAX=1200000
BAT_GPU_MAX=420000000
SCREEN_OFF_SEC=300
TOUCH_MODE="multitouch"
EOF
cat > "$MNT/etc/systemd/system/sm-t810-power.service" <<'EOF'
[Unit]
Description=SM-T810 AC/battery profiles and thermal guard
After=local-fs.target systemd-udev-trigger.service

[Service]
Type=simple
ExecStart=/usr/local/bin/sm-t810-power daemon
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

# zram swap (zstd) + VM & eMMC I/O tuning for 3 GiB RAM
cat > "$MNT/etc/default/zramswap" <<'EOF'
ALGO=zstd
PERCENT=50
EOF
mkdir -p "$MNT/etc/sysctl.d"
cat > "$MNT/etc/sysctl.d/99-t810-perf.conf" <<'EOF'
vm.swappiness = 100
vm.page-cluster = 0
vm.vfs_cache_pressure = 50
vm.dirty_background_ratio = 5
vm.dirty_ratio = 15
EOF
cat > "$MNT/etc/udev/rules.d/60-t810-io.rules" <<'EOF'
ACTION=="add|change", KERNEL=="mmcblk0", ATTR{queue/scheduler}="kyber", ATTR{queue/read_ahead_kb}="256"
EOF

# Configure user, locale, depmod, and services inside chroot
chroot "$MNT" /bin/bash -e <<CHROOT_EOF
cat > /etc/locale.gen <<'LOCALEGEN'
tr_TR.UTF-8 UTF-8
en_US.UTF-8 UTF-8
LOCALEGEN
locale-gen || true
update-locale LANG=tr_TR.UTF-8 || true
cat > /etc/default/locale <<'LOCALEDEF'
LANG=tr_TR.UTF-8
LC_ALL=tr_TR.UTF-8
LOCALEDEF
cat > /etc/default/keyboard <<'KEYBOARD'
XKBLAYOUT="tr"
XKBMODEL="pc105"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
KEYBOARD
cat > /etc/vconsole.conf <<'VCONSOLE'
KEYMAP=tr
VCONSOLE

# Normal user HknALT (password is set by the user later; locked for now)
useradd -m -s /bin/bash -G sudo,video,render,input,audio,netdev,plugdev HknALT
echo "HknALT ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/HknALT
chmod 440 /etc/sudoers.d/HknALT

# Greeter account: needs DRM/input access
if ! id "$GREETER_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /var/lib/greetd --shell /usr/sbin/nologin "$GREETER_USER"
fi
usermod -aG video,render,input,audio "$GREETER_USER" 2>/dev/null || true
install -d -m 700 -o "$GREETER_USER" -g "$GREETER_USER" /var/lib/greetd 2>/dev/null || true
# Allow root to log in at the greeter (no pam_securetty tty check)
[ -f /etc/pam.d/greetd ] && sed -i 's/^\([[:space:]]*auth.*pam_securetty\.so\)/#\1/' /etc/pam.d/greetd || true
[ -f /etc/pam.d/greetd-greeter ] && sed -i 's/^\([[:space:]]*auth.*pam_securetty\.so\)/#\1/' /etc/pam.d/greetd-greeter || true
[ -f /etc/pam.d/login ] && sed -i 's/^\([[:space:]]*auth.*pam_securetty\.so\)/#\1/' /etc/pam.d/login || true

mkdir -p /home/HknALT/.config/labwc /home/HknALT/.config/lxqt /home/HknALT/.config/pcmanfm-qt/lxqt /home/HknALT/Desktop /home/HknALT/.local/share/applications
cat > /usr/local/bin/t810-brightness <<'EOF'
#!/bin/sh
BL=/sys/class/backlight/ana38401-bl
[ -d "$BL" ] || exit 0
read -r MAX < "$BL/max_brightness"
read -r CUR < "$BL/brightness"
[ "$MAX" -gt 0 ] 2>/dev/null || MAX=255
PCT=$(( (CUR * 100 + MAX / 2) / MAX ))
set_pct() {
    p="$1"
    [ "$p" -lt 10 ] && p=10
    [ "$p" -gt 100 ] && p=100
    echo $(( (MAX * p + 50) / 100 )) > "$BL/brightness" 2>/dev/null || true
}
case "${1:-show}" in
    show) printf '%d%%\n' "$PCT" ;;
    set) set_pct "${2:-75}" ;;
    step) set_pct $(( PCT + ${2:-0} )) ;;
    cycle)
        if [ "$PCT" -lt 35 ]; then set_pct 45
        elif [ "$PCT" -lt 60 ]; then set_pct 70
        elif [ "$PCT" -lt 90 ]; then set_pct 100
        else set_pct 20
        fi
        ;;
esac
EOF
chmod 755 /usr/local/bin/t810-brightness

cat > /usr/local/bin/t810-panel-run <<'EOF'
#!/bin/sh
while true; do
    /usr/bin/lxqt-panel
    sleep 1
done
EOF
chmod 755 /usr/local/bin/t810-panel-run

cat > /home/HknALT/.config/labwc/autostart <<'AUTOSTART'
wlr-randr --output DSI-1 --scale 1.5
/usr/local/bin/t810-autorotate &
/usr/local/bin/t810-screen-idle &
lxqt-policykit-agent &
/usr/local/bin/t810-panel-run &
pcmanfm-qt --desktop --profile lxqt &
AUTOSTART

mkdir -p /home/HknALT/.config/btop
cat > /home/HknALT/.config/btop/btop.conf <<'BTOPCONF'
show_coretemp = True
cpu_sensor = "/sys/class/thermal/thermal_zone0/temp"
BTOPCONF

# LXQt panel: preferred_backend + XDG_CURRENT_DESKTOP=LXQt:labwc select wlroots WM backend
cat > /home/HknALT/.config/lxqt/lxqt.conf <<'LXQTCONF'
[General]
__userfile__=true
theme=frost
icon_theme=Adwaita
LXQTCONF
cat > /home/HknALT/.config/lxqt/panel.conf <<'PANELCONF'
[General]
__userfile__=true
panels=panel1
preferred_backend=LXQt:wlroots

[panel1]
alignment=-1
animation-duration=0
background-image=
desktop=0
hidable=false
hide-on-overlap=false
iconSize=32
lineCount=1
lockPanel=false
opacity=100
panelSize=48
plugins=mainmenu,taskbar,statusnotifier,backlight,volume,worldclock,keyboard,showdesktop
position=Bottom
reserve-space=true
show-delay=0
visible-margin=false
width=100
width-percent=true

[mainmenu]
alignment=Left
type=mainmenu

[taskbar]
alignment=Left
buttonWidth=220
closeOnMiddleClick=true
groupingEnabled=false
type=taskbar

[statusnotifier]
alignment=Right
type=statusnotifier

[backlight]
alignment=Right
click=/usr/local/bin/t810-brightness cycle
command=/usr/local/bin/t810-brightness show
icon=display-brightness-symbolic
maxWidth=120
repeat=true
repeatTimer=2
runWithBash=false
text=%1
tooltip=Parlaklik (Tikla: 20/45/70/100%, Tekerlek: +/-10%)
type=customcommand
wheelDown=/usr/local/bin/t810-brightness step -10
wheelUp=/usr/local/bin/t810-brightness step +10

[volume]
alignment=Right
device=0
type=volume

[worldclock]
alignment=Right
type=worldclock

[keyboard]
alignment=Right
command=printf Keyboard
icon=input-keyboard
maxWidth=200
repeat=false
runWithBash=true
click=sm-t810-power keyboard toggle
text=Keyboard
tooltip=On-Screen Keyboard (show/hide)
type=customcommand

[showdesktop]
alignment=Right
type=showdesktop
PANELCONF

# PCManFM-qt desktop: wallpaper, clean desktop (no untrusted .desktop badges)
cp /usr/share/pcmanfm-qt/lxqt/settings.conf /home/HknALT/.config/pcmanfm-qt/lxqt/settings.conf
sed -i -e 's|^DesktopShortcuts=.*|DesktopShortcuts=|' \
       -e 's|^Wallpaper=.*|Wallpaper=/usr/share/lxqt/wallpapers/waves-logo.png|' \
       -e 's|^WallpaperMode=.*|WallpaperMode=zoom|' \
       -e 's|^IconThemeName=.*|IconThemeName=Adwaita|' \
       -e 's|^FallbackIconThemeName=.*|FallbackIconThemeName=hicolor|' \
       -e 's|^Terminal=.*|Terminal=qterminal|' \
       /home/HknALT/.config/pcmanfm-qt/lxqt/settings.conf

# On-Screen Keyboard launcher in the LXQt menu (system-wide, no desktop icon)
mkdir -p /usr/share/applications
cat > /usr/share/applications/t810-keyboard.desktop <<'KBD'
[Desktop Entry]
Type=Application
Name=On-Screen Keyboard
Comment=Show or hide the virtual keyboard
Exec=sm-t810-power keyboard toggle
Icon=input-keyboard
Terminal=false
Categories=Utility;Accessibility;
KBD
chmod 644 /usr/share/applications/t810-keyboard.desktop
rm -f /home/HknALT/Desktop/keyboard.desktop /home/HknALT/.local/share/applications/t810-keyboard.desktop
touch /home/HknALT/.config/labwc/.t810_lxqt_v2
chown -R HknALT:HknALT /home/HknALT/.config /home/HknALT/Desktop /home/HknALT/.local

cat > /usr/share/applications/t810-control.desktop <<'CTRL'
[Desktop Entry]
Type=Application
Name=SM-T810 Kontrol Merkezi
Comment=Islemci, guc, sicaklik, ekran suresi ve dokunmatik ayarlari
Exec=/usr/local/bin/t810-control
Icon=preferences-system
Terminal=false
Categories=Settings;System;
CTRL
chmod 644 /usr/share/applications/t810-control.desktop

cat > /usr/share/applications/t810-yt.desktop <<'YT'
[Desktop Entry]
Type=Application
Name=Panodan YouTube Oynat (Dusuk Guc)
Comment=Kopyalanan YouTube baglantisini mpv 720p H.264 ile oynat
Exec=/usr/local/bin/t810-yt
Icon=video-x-generic
Terminal=false
Categories=AudioVideo;Video;
YT
chmod 644 /usr/share/applications/t810-yt.desktop

if [ -d "/lib/modules/${KERNEL_RELEASE}" ]; then
    depmod -a "${KERNEL_RELEASE}" || true
fi

# Native 10-finger hardware multitouch + passive right-click/double-tap gestures by default
systemctl enable ssh NetworkManager bluetooth earlyoom zramswap seatd greetd t810-kboot-mark t810-usb-rndis sm-t810-power t810-touch-gestures
systemctl mask suspend.target sleep.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target getty@tty1.service
CHROOT_EOF

cleanup
trap - EXIT

echo ">>> Checking ext4 filesystem"
e2fsck -fy "$IMG" || true

echo ">>> Compressing rootfs with zstd"
zstd -T0 -9 --rm "$IMG" -o "$OUT_DIR/debian-arm64.img.zst"
(cd "$OUT_DIR" && sha256sum debian-arm64.img.zst > SHA256SUMS.txt)
ls -lh "$OUT_DIR"
