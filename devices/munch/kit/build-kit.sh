#!/bin/bash
# Build the public, firmware-free half of a Munch kit.
#
# usage: devices/munch/kit/build-kit.sh OUT_DIR [VERSION]
#
# OUT_DIR/munch-kit-VERSION.zip holds:
#   prebuilt/kernel-munch.bin   XNU with this phone's drivers (no firmware)
#   prebuilt/kernel-munch.ver   its version
#   prebuilt/userland/          our programs and libraries for iOS
#   prebuilt/userland-files/    signed files that assemble.sh stages into the image
#   prebuilt/silicium/          Mu-Silicium's UEFI, boot shim and device tree
#   source/                     this repository at HEAD
#   assemble.sh, assemble.bat, README.md
#   prebuilt/BUILD, prebuilt/SHA256SUMS
#
# Nothing of Apple's and no phone firmware goes into the kit. The iOS 16.5 IPSW is
# used only to link the userland; the phone's firmware is pulled later by
# assemble.sh on the user's own computer.
#
# Needs: bash, make, clang/llvm, python3, 7z (23 or newer), the Theos Linux
# toolchain with sdks/iPhoneOS16.5.sdk ($THEOS), and ldid on PATH ($LDID).
# `make kernel` installs the kernel's cctools (ld64) through xnu-deps/setup.sh.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)

usage() {
	cat <<'EOF'
Usage: devices/munch/kit/build-kit.sh OUT_DIR [VERSION]

Builds a Munch kernel and a source-compiled iOS 16.5 userland kit. OUT_DIR must
be outside the checkout. Set IPSW=/path/to/iPhone10,3,iPhone10,6_16.5_20F66_Restore.ipsw
to reuse a local IPSW; otherwise it is downloaded from Apple's public servers
and removed afterwards.

Set PACKAGE_ONLY=1 to package existing kernel/userland build output without
building it again.
EOF
}

die() {
	echo "build-kit: $*" >&2
	exit 1
}

if [ "${1:-}" = --help ] || [ "${1:-}" = -h ]; then
	usage
	exit 0
fi
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || { usage >&2; exit 2; }

OUT=$(realpath -m "$1")
VERSION=${2:-$(git -C "$ROOT" rev-parse --short=8 HEAD)}
JOBS=${JOBS:-$(nproc)}
IPSW_NAME=iPhone10,3,iPhone10,6_16.5_20F66_Restore.ipsw
KIT_NAME=munch-kit-$VERSION
DEST=$OUT/$KIT_NAME
ZIP=$OUT/$KIT_NAME.zip

[[ "$VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || die "invalid version: $VERSION"
[ "$OUT" != / ] || die "OUT_DIR cannot be /"
case "$OUT/" in "$ROOT/"*) die "OUT_DIR must be outside the checkout" ;; esac
mkdir -p "$OUT"
[ ! -e "$DEST" ] && [ ! -e "$ZIP" ] || die "output already exists: $DEST or $ZIP"
if [ "${ALLOW_DIRTY:-0}" != 1 ]; then
	git -C "$ROOT" diff --quiet HEAD -- || die "commit tracked changes before building a release kit (or set ALLOW_DIRTY=1)"
fi

LDID=${LDID:-ldid}
command -v "$LDID" >/dev/null || die "ldid is required (set LDID or add the Theos toolchain to PATH)"
export LDID

STAGE=$(mktemp -d "$OUT/.munch-kit-build.XXXXXX")
downloaded_ipsw=
cleanup() {
	rm -rf -- "$STAGE"
	if [ -n "$downloaded_ipsw" ]; then rm -f -- "$downloaded_ipsw"; fi
}
trap cleanup EXIT

log() { echo "build-kit: $*"; }
fail_log() {
	local file=$1
	if [ -f "$file" ]; then tail -40 "$file"; fi
	die "$2 (log: $file)"
}

if [ "${PACKAGE_ONLY:-0}" != 1 ]; then
	log "configuring and building the Munch kernel (-j$JOBS)"
	if ! make -C "$ROOT" munch_defconfig DEVICE=munch > "$OUT/munch-kit.config.log" 2>&1; then
		fail_log "$OUT/munch-kit.config.log" "Munch configuration failed"
	fi
	# The QCA6390 is run by Linux's ath11k (tools/mk-ath11k.sh). xnu-build.sh links its object
	# only when it is already there, so without this step the kernel is built with hakios.lx.c's
	# stubs instead: no Wi-Fi, and the QCA6390's Bluetooth side never comes up either
	# (devices/munch/README.md: Bluetooth starts after the Wi-Fi radio's bring-up).
	log "building the Wi-Fi driver (ath11k)"
	if ! (
		cd "$ROOT"
		[ -d xnu-src/xnu-8796.121.2 ] || xnu/apply.sh
		[ -e xnu-deps/host/bin/ld64 ] || xnu-deps/setup.sh
		tools/mk-ath11k.sh
	) > "$OUT/munch-kit.ath11k.log" 2>&1; then
		fail_log "$OUT/munch-kit.ath11k.log" "the Wi-Fi driver (ath11k) did not build"
	fi
	if ! make -C "$ROOT" kernel DEVICE=munch JOBS="$JOBS" > "$OUT/munch-kit.kernel.log" 2>&1; then
		fail_log "$OUT/munch-kit.kernel.log" "kernel build failed"
	fi
fi
[ -s "$ROOT/hakios-kernel" ] || die "kernel build produced no hakios-kernel"
# A kernel without ath11k still builds and boots, but the phone then has no Wi-Fi and no Bluetooth.
grep -aq 'ath11k_core_init' "$ROOT/hakios-kernel" ||
	die "the kernel has no ath11k Wi-Fi driver (the QCA6390 stays off, Bluetooth included)"
if [ "${PACKAGE_ONLY:-0}" != 1 ]; then
	source "$ROOT/xnu-env.sh"
	command -v ld64 >/dev/null || die "cctools ld64 is unavailable after kernel setup; check the Theos toolchain"
fi
KVER=$(python3 "$ROOT/tools/kernel-version.py")
case "$KVER" in *-sm8250-*) ;; *) die "kernel version does not identify the Munch SoC: $KVER" ;; esac

if [ "${PACKAGE_ONLY:-0}" != 1 ]; then
	sysimage=$ROOT/sysimage
	needs_unpack=0
	for marker in .done-rootfs .done-cryptex .done-cryptex-app; do
		[ -f "$sysimage/$marker" ] || needs_unpack=1
	done
	[ -s "$sysimage/rootfs.dmg" ] || needs_unpack=1
	[ -s "$sysimage/DeviceTree.d22ap.im4p" ] || needs_unpack=1
	if [ "$needs_unpack" = 1 ]; then
		IPSW=${IPSW:-}
		if [ -z "$IPSW" ]; then
			IPSW=$OUT/$IPSW_NAME
			downloaded_ipsw=$IPSW
			url=$(curl -fsSL --retry 5 --retry-delay 15 --retry-all-errors \
				https://api.ipsw.me/v4/ipsw/iPhone10,3/20F66 |
				python3 -c 'import json,sys; print(json.load(sys.stdin)["url"])') ||
				die "could not find the iOS 16.5 IPSW URL"
			case "$url" in
				https://updates.cdn-apple.com/*|https://*.apple.com/*) ;;
				*) die "unexpected IPSW download host: $url" ;;
			esac
			log "downloading the iOS 16.5 IPSW from Apple"
			curl -fL --retry 5 --retry-delay 15 --retry-all-errors -C - -o "$IPSW" "$url" ||
				die "IPSW download failed"
		else
			IPSW=$(realpath -e "$IPSW") || die "IPSW does not exist: $IPSW"
		fi
		if [ ! -s "$sysimage/rootfs.dmg" ] && [ -f "$sysimage/.done-rootfs" ]; then
			rm -f -- "$sysimage/.done-rootfs"
		fi
		log "extracting iOS 16.5 system inputs (not included in the kit)"
		if ! (cd "$ROOT" && KEEP=1 bash sysimage/unpack.sh "$IPSW") > "$OUT/munch-kit.ipsw.log" 2>&1; then
			fail_log "$OUT/munch-kit.ipsw.log" "IPSW extraction failed"
		fi
		[ -s "$sysimage/rootfs.dmg" ] || die "IPSW extraction did not retain rootfs.dmg"
		if [ -n "$downloaded_ipsw" ]; then
			rm -f -- "$downloaded_ipsw"
			downloaded_ipsw=
		fi
	fi

	log "building the Munch userland from source"
	if ! (
		cd "$ROOT/userland"
		# JOBS in build.sh is a list of launchd job labels, not a job count: keep it out.
		env -u JOBS \
			HAKIOS_DEVICE=munch \
			TELEPHONY=0 \
			MUNCH_COMMCENTER=1 \
			MUNCH_DATA=1 \
			MUNCH_SMS=1 \
			MUNCH_VOICE=1 \
			MUNCH_EFS=0 \
			MUNCH_BT_AUDIO=0 \
			INCLUDE_WIFI_NETWORK=0 \
			APPLEID=0 \
			GNSS=1 \
			WIFI_AUTOJOIN=1 \
			WEATHER=1 \
			GL=1 \
			REST=1 \
			METAL=1 \
			bash build.sh
	) > "$OUT/munch-kit.userland.log" 2>&1; then
		fail_log "$OUT/munch-kit.userland.log" "userland build failed"
	fi
fi

for f in "$ROOT/userland/root.apfs" "$ROOT/userland/system.apfs" \
	"$ROOT/userland/hello" "$ROOT/userland/obj/init" "$ROOT/userland/obj/child" \
	"$ROOT/userland/obj/stage0" "$ROOT/userland/obj/var_store" \
	"$ROOT/userland/obj/kit-files.list" "$ROOT/userland/obj/kit-files"; do
	[ -e "$f" ] || die "userland build output is missing: $f"
done

D=$STAGE/$KIT_NAME
PRE=$D/prebuilt
mkdir -p "$D/source" "$PRE/userland" "$PRE/userland-files" "$PRE/silicium"
git -C "$ROOT" archive HEAD | tar -x -C "$D/source"
cp "$ROOT/devices/munch/kit/assemble.sh" "$ROOT/devices/munch/kit/assemble.bat" \
	"$ROOT/devices/munch/kit/README.md" "$D/"
cp "$ROOT/hakios-kernel" "$PRE/kernel-munch.bin"
printf '%s\n' "$KVER" > "$PRE/kernel-munch.ver"
cp -a "$ROOT/devices/munch/prebuilt/." "$PRE/silicium/"
[ -e "$PRE/silicium/ramdisk" ] || printf 'dummy' > "$PRE/silicium/ramdisk"

# Every program and library the source build produced. The signed copies of the
# feature blocks are in obj/kit-files; they are the same files here, but copy them
# over the plain ones so a future signing step cannot be missed.
cp -p "$ROOT/userland/hello" "$PRE/userland/"
find "$ROOT/userland/obj" -maxdepth 1 -type f \
	! -name '*.o' ! -name '*.new' ! -name 'kit-files.list' \
	-exec cp -p {} "$PRE/userland/" \;
while IFS= read -r output; do
	case "$output" in
		obj/*)
			src=$ROOT/userland/obj/kit-files/$output
			[ -s "$src" ] || die "signed userland output is missing: $src"
			cp -p "$src" "$PRE/userland/${output#obj/}"
			;;
	esac
done < <(LC_ALL=C sort -u "$ROOT/userland/obj/kit-files.list")
# root/... are the files assemble.sh stages into the image.
[ -d "$ROOT/userland/obj/kit-files/root" ] || die "userland kit has no root/ files"
mkdir -p "$PRE/userland-files/root"
cp -a "$ROOT/userland/obj/kit-files/root/." "$PRE/userland-files/root/"

for f in init child stage0 var_store system.manifest; do
	[ -s "$PRE/userland/$f" ] || die "userland kit is missing $f"
done
[ -s "$PRE/userland/libhakios.metal.dylib" ] || die "userland kit is missing the Metal driver"
[ -s "$PRE/userland-files/root/lib/libhakios.munch-commcenter.dylib" ] ||
	die "userland kit is missing the CommCenter file"

cat > "$PRE/BUILD" <<EOF
munch kit $VERSION
built $(date -u '+%Y-%m-%d %H:%M UTC') from $(git -C "$ROOT" rev-parse HEAD)
kernel: $KVER
userland: source build; MUNCH_COMMCENTER=1 MUNCH_DATA=1 MUNCH_SMS=1 MUNCH_VOICE=1
          GNSS=1 WIFI_AUTOJOIN=1 WEATHER=1 GL=1 REST=1 METAL=1
not included: IPSW/system images, phone firmware/EFS, saved Wi-Fi, Bluetooth audio HAL, Apple ID assets
EOF

for ext in ipsw dmg apfs mbn mdt tlv fw; do
	if find "$PRE" -type f -iname "*.$ext" -print -quit | grep -q .; then
		die "refusing to package a phone firmware or iOS image (found *.$ext)"
	fi
done
if find "$PRE" -type f \( -path '*/fw/*' -o -path '*/munch-backups/*' \) -print -quit | grep -q .; then
	die "refusing to package phone-specific firmware or backups"
fi
(cd "$PRE" && LC_ALL=C find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)

python3 - "$STAGE" "$KIT_NAME" <<'PYTHON'
import os
import sys
import zipfile

out, name = sys.argv[1:]
root = os.path.join(out, name)
archive = os.path.join(out, name + ".zip")
with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for top, dirs, files in os.walk(root):
        dirs.sort()
        for filename in sorted(files):
            path = os.path.join(top, filename)
            z.write(path, os.path.relpath(path, out))
PYTHON

mv "$D" "$DEST"
mv "$STAGE/$KIT_NAME.zip" "$ZIP"
log "created $ZIP ($(du -h "$ZIP" | cut -f1))"
