#!/usr/bin/env bash
set -euo pipefail

MODULES_TAR="${1:?usage: build_debian_rootfs.sh <modules.tar.xz> <kernel.release> <out_dir>}"
KERNEL_RELEASE="$(tr -d '\r\n' < "${2:?}")"
OUT_DIR="${3:?}"
mkdir -p "$OUT_DIR"

IMG="$OUT_DIR/debian-arm64.img"
MNT="/mnt/t810-rootfs"
IMG_SIZE_MB=4096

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

PKGS="systemd,systemd-sysv,udev,dbus,sudo,locales,openssh-server,network-manager,wpasupplicant,bluez,zram-tools,earlyoom,ca-certificates,curl,nano,htop,iproute2,iputils-ping,kmod,udhcpd,wireless-regdb,seatd,greetd,labwc,waybar,foot,fuzzel,wvkbd,wl-clipboard,libgl1-mesa-dri,libegl-mesa0,libgles2,libgl1,mesa-utils,kmscube,pipewire,pipewire-pulse,wireplumber,alsa-utils,brightnessctl"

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
127.0.0.1 localhost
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
RuntimeWatchdogSec=60s
RebootWatchdogSec=2min
EOF

# kboot-t810 2-boot ledger marker service
cat > "$MNT/etc/systemd/system/t810-kboot-mark.service" <<'EOF'
[Unit]
Description=Mark SM-T810 kboot-t810 boot as healthy in sec_log
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo "<3>KBOOT: up" > /dev/kmsg'
RemainAfterExit=yes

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

# SSH: allow password login for tablet user
mkdir -p "$MNT/etc/ssh/sshd_config.d"
cat > "$MNT/etc/ssh/sshd_config.d/t810.conf" <<'EOF'
PasswordAuthentication yes
PermitRootLogin no
EOF

# greetd auto-login into labwc Wayland session
mkdir -p "$MNT/etc/greetd"
cat > "$MNT/etc/greetd/config.toml" <<'EOF'
[terminal]
vt = 1

[default_session]
command = "labwc"
user = "tablet"
EOF

# zram swap for 3 GiB RAM comfort
cat > "$MNT/etc/default/zramswap" <<'EOF'
ALGO=lz4
PERCENT=50
EOF

# Configure user, locale, depmod, and services inside chroot
chroot "$MNT" /bin/bash -e <<CHROOT_EOF
echo "en_US.UTF-8 UTF-8" > /etc/locale.gen
locale-gen || true
update-locale LANG=en_US.UTF-8 || true

useradd -m -s /bin/bash -G sudo,video,render,input,audio,netdev,plugdev tablet
echo "tablet:tablet" | chpasswd
echo "tablet ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/tablet
chmod 440 /etc/sudoers.d/tablet

mkdir -p /home/tablet/.config/labwc
cat > /home/tablet/.config/labwc/autostart <<'AUTOSTART'
waybar &
AUTOSTART
chown -R tablet:tablet /home/tablet/.config

if [ -d "/lib/modules/${KERNEL_RELEASE}" ]; then
    depmod -a "${KERNEL_RELEASE}" || true
fi

systemctl enable ssh NetworkManager bluetooth earlyoom zramswap greetd t810-kboot-mark t810-usb-rndis
CHROOT_EOF

cleanup
trap - EXIT

echo ">>> Checking ext4 filesystem"
e2fsck -fy "$IMG" || true

echo ">>> Compressing rootfs with zstd"
zstd -T0 -9 --rm "$IMG" -o "$OUT_DIR/debian-arm64.img.zst"
(cd "$OUT_DIR" && sha256sum debian-arm64.img.zst > SHA256SUMS.txt)
ls -lh "$OUT_DIR"
