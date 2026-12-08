#!/bin/bash
# Build the Munch kit's kernel and userland from this checkout, then package them with
# the checked-in UEFI and System Check assets. The IPSW is used only to link userland.
#
# usage: devices/munch/kit/build-kit.sh OUT_DIR VERSION
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
OUT=$(realpath -m "${1:?usage: build-kit.sh OUT_DIR VERSION}")
VERSION=${2:?usage: build-kit.sh OUT_DIR VERSION}
JOBS=${JOBS:-$(nproc)}
IPSW_SIZE=6165698198
STATIC=devices/munch/kit/prebuilt
NAME=munch-kit-$VERSION
D=$OUT/$NAME

log() { echo "build-kit: $*"; }
die() { echo "build-kit: $*" >&2; exit 1; }

[[ "$VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid version: $VERSION"
mkdir -p "$OUT"
IPSW=$(mktemp "$OUT/munch-20F66.XXXXXX.ipsw")
cleanup() { rm -f "$IPSW" "$IPSW.part"; }
trap cleanup EXIT

cd "$ROOT"
if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
	die "build from a clean checkout so the binaries and source archive match"
fi
COMMIT=$(git rev-parse HEAD)
[ -d "$STATIC/apps" ] && [ -d "$STATIC/silicium" ] || die "missing checked-in kit app or UEFI assets"
[ ! -d userland/obj ] || die "userland/obj already exists; build from a clean checkout"

log "Munch kernel from $COMMIT"
make munch_defconfig DEVICE=munch
make kernel DEVICE=munch JOBS="$JOBS" > "$OUT.kernel.log" 2>&1 ||
	{ tail -40 "$OUT.kernel.log"; die "the kernel did not build (log: $OUT.kernel.log)"; }
K=hakios-kernel
[ -s "$K" ] || die "make kernel did not produce $K"
KVER=$(python3 tools/kernel-version.py)

log "iOS 16.5 system files for linking only"
url=$(curl -fsSL --retry 5 --retry-delay 15 --retry-all-errors \
	https://api.ipsw.me/v4/ipsw/iPhone10,3/20F66 |
	python3 -c 'import json,sys; print(json.load(sys.stdin)["url"])') ||
	die "could not get the iPhone X iOS 16.5 IPSW URL"
python3 - "$url" <<'PY'
import sys
from urllib.parse import urlparse

url = urlparse(sys.argv[1])
host = url.hostname or ""
if url.scheme != "https" or not (
    host == "apple.com"
    or host.endswith(".apple.com")
    or host == "cdn-apple.com"
    or host.endswith(".cdn-apple.com")
):
    sys.exit("build-kit: refusing an IPSW URL outside Apple's HTTPS domains")
PY
curl -fL --retry 5 --retry-delay 15 --retry-all-errors -o "$IPSW.part" "$url" ||
	die "the IPSW download failed"
[ "$(stat -c %s "$IPSW.part")" = "$IPSW_SIZE" ] || die "the downloaded IPSW has an unexpected size"
mv "$IPSW.part" "$IPSW"
(cd "$ROOT" && bash sysimage/unpack.sh "$IPSW") > "$OUT.ipsw.log" 2>&1 ||
	{ tail -30 "$OUT.ipsw.log"; die "the IPSW files were not unpacked (log: $OUT.ipsw.log)"; }
rm -f "$IPSW"

log "Munch userland and Mesa"
(cd "$ROOT/userland" && HAKIOS_DEVICE=munch GL=1 REST=1 METAL=1 COMPILE_ONLY=1 bash build.sh) \
	> "$OUT.userland.log" 2>&1 ||
	{ tail -40 "$OUT.userland.log"; die "the userland did not build (log: $OUT.userland.log)"; }
U=userland/obj
[ -s userland/hello ] || die "the userland build has no hello"
for f in ipainstall IPAInstaller libhakios.ui.dylib libhakios.pb.dylib libhakios.search.dylib \
	libhakios.np.dylib libhakios.air.dylib libhakios.metal.dylib libhakios.alioth-app.dylib \
	libhakios.appgl.dylib libhakios.appgl-inject.dylib libhakios.media.dylib; do
	[ -s "$U/$f" ] || die "the userland build has no $f"
done

log "assembling the kit"
rm -rf "$D" "$D.zip"
mkdir -p "$D/prebuilt/apps" "$D/prebuilt/silicium" "$D/prebuilt/userland" "$D/source"
cp -a "$STATIC/apps/." "$D/prebuilt/apps/"
cp -a "$STATIC/silicium/." "$D/prebuilt/silicium/"
cp -p "$K" "$D/prebuilt/kernel-munch.bin"
printf '%s\n' "$KVER" > "$D/prebuilt/kernel-munch.ver"
find "$U" -maxdepth 1 -type f ! -name '*.o' ! -name '*.h' ! -name '*.new' \
	-exec cp -p {} "$D/prebuilt/userland/" \;
cp -p userland/hello "$D/prebuilt/userland/hello"
git archive HEAD | tar -xf - -C "$D/source"
cp devices/munch/kit/assemble.sh devices/munch/kit/assemble.bat devices/munch/kit/README.md "$D/"
chmod 755 "$D/assemble.sh"

cat > "$D/prebuilt/BUILD" <<EOF
munch kit $VERSION
built $(date -u '+%Y-%m-%d %H:%M UTC') from $COMMIT
source: $COMMIT
kernel version: $KVER
userland: HAKIOS_DEVICE=munch GL=1 REST=1 METAL=1 COMPILE_ONLY=1
EOF
(cd "$D/prebuilt" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
(cd "$D/prebuilt" && sha256sum --check --quiet SHA256SUMS)
if find "$D/prebuilt" -type f | grep -E -i '\.(ipsw|apfs|dmg|mbn|mdt|tlv|img|fw)$'; then
	die "a firmware or Apple image file was staged in the kit"
fi
python3 - "$OUT" "$NAME" <<'PY'
import os
import sys
import zipfile

out, name = sys.argv[1:]
with zipfile.ZipFile(os.path.join(out, name + ".zip"), "w", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
    for top, dirs, files in os.walk(os.path.join(out, name)):
        dirs.sort()
        for filename in sorted(files):
            path = os.path.join(top, filename)
            archive.write(path, os.path.relpath(path, out))
PY
log "$OUT/$NAME.zip: $(du -h "$D.zip" | cut -f1) (kernel $(du -h "$D/prebuilt/kernel-munch.bin" | cut -f1), $(find "$D/prebuilt/userland" -maxdepth 1 -type f | wc -l) userland files)"
