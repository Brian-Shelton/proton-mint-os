#!/usr/bin/env bash
# Builds a Linux Mint 22.3 Cinnamon ISO with Proton VPN, Mail and Pass. Run with sudo.
set -euo pipefail

BASE=https://mirrors.edge.kernel.org/linuxmint/stable/22.3
ISO=linuxmint-22.3-cinnamon-64bit.iso
VPN_REPO=protonvpn-stable-release_1.0.10_all.deb
WORK=${WORK_DIR:-/tmp/vaultos}
OUT=${OUTPUT_ISO:-$PWD/VaultOS-22.3.iso}
ROOT=$WORK/root

[ "$EUID" -eq 0 ] || { echo "Run with sudo"; exit 1; }

apt-get update
apt-get install -y squashfs-tools xorriso wget
mkdir -p "$WORK"; cd "$WORK"

echo "==> Downloading and checking Mint"
wget -nv -O "$ISO" "$BASE/$ISO"
wget -nv -O sha256sum.txt "$BASE/sha256sum.txt"
grep "$ISO" sha256sum.txt | sha256sum -c -

echo "==> Unpacking"
xorriso -osirrox on -indev "$ISO" \
  -extract /casper/filesystem.squashfs old.squashfs \
  -extract /md5sum.txt md5sum.txt
unsquashfs -d "$ROOT" old.squashfs
rm old.squashfs

echo "==> Downloading Proton packages"
wget -nv -O "$ROOT/tmp/vpn-repo.deb" \
  "https://repo.protonvpn.com/debian/dists/stable/main/binary-all/$VPN_REPO"
wget -nv -O "$ROOT/tmp/mail.deb" https://proton.me/download/mail/linux/ProtonMail-desktop-beta.deb
wget -nv -O "$ROOT/tmp/pass.deb" https://proton.me/download/PassDesktop/linux/x64/ProtonPass.deb

echo "==> Installing inside Mint"
cleanup() { for m in dev/pts dev proc sys run; do umount -l "$ROOT/$m" 2>/dev/null || true; done; }
trap cleanup EXIT
mount --bind /dev "$ROOT/dev"
mount --bind /dev/pts "$ROOT/dev/pts"
mount -t proc proc "$ROOT/proc"
mount -t sysfs sys "$ROOT/sys"
mount -t tmpfs tmpfs "$ROOT/run"

mv "$ROOT/etc/resolv.conf" "$WORK/resolv.orig"
cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$ROOT/usr/sbin/policy-rc.d"
chmod +x "$ROOT/usr/sbin/policy-rc.d"

chroot "$ROOT" /bin/bash -euo pipefail <<'CHROOT'
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y /tmp/vpn-repo.deb
apt-get update
apt-get install -y proton-vpn-gnome-desktop /tmp/mail.deb /tmp/pass.deb jq

# Find the real launcher names instead of guessing them
apps=$(cd /usr/share/applications && ls | grep -i proton)
apps="$apps firefox.desktop nemo.desktop org.gnome.Terminal.desktop"
json=$(printf '%s\n' $apps | jq -R . | jq -sc .)

# Pin to the panel
f='/usr/share/cinnamon/applets/grouped-window-list@cinnamon.org/settings-schema.json'
jq --argjson a "$json" '."pinned-apps".default = $a' "$f" > /tmp/schema.json
cat /tmp/schema.json > "$f"

# Menu favorites and purple theme
cat > /usr/share/glib-2.0/schemas/zz_vaultos.gschema.override <<SCHEMA
[org.cinnamon]
favorite-apps=$(echo "$json" | tr '"' "'")

[org.cinnamon.desktop.interface]
gtk-theme='Mint-Y-Dark-Purple'
icon-theme='Mint-Y-Purple'

[org.cinnamon.theme]
name='Mint-Y-Dark-Purple'
SCHEMA
glib-compile-schemas /usr/share/glib-2.0/schemas

apt-get clean
rm -rf /tmp/*
CHROOT

rm "$ROOT/usr/sbin/policy-rc.d" "$ROOT/etc/resolv.conf"
mv "$WORK/resolv.orig" "$ROOT/etc/resolv.conf"
cleanup
# Never pack the live system mounts into the image
if grep -q " $ROOT/" /proc/mounts; then echo "Mounts still active"; exit 1; fi

echo "==> Repacking"
chroot "$ROOT" dpkg-query -W -f='${Package}\t${Version}\n' > filesystem.manifest
du -sx --block-size=1 "$ROOT" | cut -f1 > filesystem.size
mksquashfs "$ROOT" filesystem.squashfs -noappend -comp zstd -Xcompression-level 19
rm -rf "$ROOT"

for f in filesystem.squashfs filesystem.size filesystem.manifest; do
  sum=$(md5sum "$f" | cut -d' ' -f1)
  sed -i "s|^[0-9a-f]*  \./casper/$f\$|$sum  ./casper/$f|" md5sum.txt
done

# "replay" keeps Mint's original BIOS/UEFI boot setup
rm -f "$OUT"
xorriso -indev "$ISO" -outdev "$OUT" -boot_image any replay \
  -update filesystem.squashfs /casper/filesystem.squashfs \
  -update filesystem.size /casper/filesystem.size \
  -update filesystem.manifest /casper/filesystem.manifest \
  -update md5sum.txt /md5sum.txt

echo "Build complete: $OUT"
