#!/bin/bash
# LineageOS 24.0 for the Pixel 3a (sargo): one command. Installed as ~/bin/sargo.
#
#   sargo update     pull LineageOS, apply patches/ to it, commit the upstream kernel fixes that
#                    apply as is, build the kernel and test it on the phones (RAM boot: nothing
#                    is flashed; skipped when this same image has passed). On PASS: push the
#                    kernel, build the ROM with it, boot that on this machine's phone, publish it
#                    as a GitHub release and install it on every phone in phones.conf (no taps).
#                    On FAIL it stops there: no ROM build, nothing published or installed.
#                    When nothing that goes into the ROM changed since the last release, it stops
#                    after the pull (3 minutes instead of 1 to 3 hours)
#   sargo update --force   build and publish even then
#   sargo install    install the newest release on the phone (args: --all | tested | rom.zip [gapps.zip])
#   sargo test       test this kernel tree on the phone without building the ROM (a kernel change
#                    in progress). The ROM then ships this same kernel build
#
# SARGO_SKIP_HOSTS="gpu" keeps the test and the install off those machines' phones; their checks
# run on this machine's phone instead.
#
# One sargo command runs at a time (they share the build tree and the phone).
# Logs: ~/sargo-bpf-test/logs/; test reports: ~/sargo-logs/; results: boot-test/results.tsv.
set -euo pipefail
HERE=$(dirname "$(readlink -f "$0")")
SRC=$(cd "$HERE/../.." && pwd)

case ${1:-} in
  install) shift; exec bash "$HERE/phone-install-24.sh" "$@" ;;
  test) shift; exec bash "$HERE/sargo-test.sh" "$@" ;;
  update) FORCE=; [ "${2:-}" = --force ] && FORCE=1 ;;
  *) sed -n '2,19p' "$0"; exit 1 ;;
esac

T=~/android/lineage-24.0
OUT=$T/out/target/product/sargo
LOG=~/sargo-bpf-test/logs/build-24.log
REPO=xbill9/android_kernel_google_msm-4.9
DATE=$(date +%Y%m%d-%H%M)   # unique, so a rebuild never replaces a published release
TAG=lineage-24.0-sargo-$DATE
DIR=~/sargo-bpf-test/build-24.0-$DATE
step() { echo; echo "== $(date +%T) $*"; }
stop() { echo; echo "== STOPPED: $*"; exit 1; }

. "$HERE/sargo-lock.sh"; sargo_lock "sargo update"
export SARGO_LOCK_OWNER=$$   # the test below runs under this lock

step "1/6 pull: kernel tree, upstream kernel fixes, LineageOS; apply our patches"
git -C "$SRC" pull -q --ff-only || stop "this kernel tree and GitHub main have diverged; merge them first"
bash "$SRC/backport-tools/check-upstream.sh" --apply
bash "$HERE/patches.sh" check || stop "repo sync would discard the work above"
cp "$HERE/local_manifest-sargo.xml" "$T/.repo/local_manifests/sargo.xml"
cd "$T"
# A project the local manifest moves to another repository needs --force-sync once: repo will not
# swap a checked-out project's git dir by itself. Do it for those projects only, when they have no
# local changes or branches to lose.
SYNCLOG=~/sargo-bpf-test/logs/repo-sync.log
if ! repo sync -c -j8 --no-tags --no-clone-bundle --optimized-fetch 2>&1 | tee "$SYNCLOG"; then
  moved=$(grep -oE 'use `repo sync --force-sync [^`]+`' "$SYNCLOG" | awk '{print $NF}' | tr -d '`' | sort -u)
  [ -n "$moved" ] || stop "repo sync failed (above)"
  for p in $moved; do
    [ -z "$(git -C "$p" status --porcelain)$(git -C "$p" for-each-ref refs/heads)" ] \
      || stop "repo sync wants --force-sync for $p, which has local changes or branches; save them, then run repo sync --force-sync $p"
  done
  echo "moved to another repository: $moved (force-sync)"
  repo sync -c --force-sync --no-tags --no-clone-bundle $moved || stop "repo sync --force-sync $moved failed (above)"
  repo sync -c -j8 --no-tags --no-clone-bundle --optimized-fetch || stop "repo sync failed (above)"
fi
bash "$HERE/patches.sh" apply || stop "a patch does not apply (above)"
# The ROM builds this tree's HEAD, including fixes not pushed yet; they are pushed only on PASS.
# KC is the commit kbuild.sh --rom builds: the newest one that changed the kernel source.
KC=$(git -C "$SRC" log -1 --format=%H HEAD -- . ':(exclude)backport-tools' ':(exclude,glob)*.md')
echo "kernel: $(git -C "$SRC" log -1 --format='%h %s' "$KC" | cut -c1-80)"
# What this build is made of: the kernel commit and every project's revision (with our patches),
# without LineageOS's own website, wiki and script projects, which the build does not read.
STATE_FILE=~/sargo-bpf-test/last-published.state
{ echo "kernel $KC"; repo manifest -r -o - 2>/dev/null | python3 -Ic '
import sys, xml.etree.ElementTree as X
for p in X.parse(sys.stdin).getroot().iter("project"):
    path = p.get("path") or p.get("name")
    if not path.startswith(("lineage/", "kernel/google/msm-4.9", "tools/extract-utils")):
        print(path, p.get("revision"))'; } | sort > "$STATE_FILE.new" || true
[ "$(wc -l < "$STATE_FILE.new")" -gt 100 ] || stop "could not read the project revisions"
CHANGED=$(comm -13 <(sort "$STATE_FILE" 2>/dev/null) "$STATE_FILE.new" | cut -d' ' -f1)
if [ -z "$CHANGED" ] && [ -z "$FORCE" ]; then
  step "done: nothing in the ROM changed since the last release (sargo update --force builds anyway)"; exit 0
fi
echo "changed since the last release: $(head -20 <<< "$CHANGED" | paste -sd' ')"

# The kernel first and by itself: its LTO link and the Java compilers do not fit in memory together
# (2026-12-15: 84 minutes for a link that takes 15 alone). The ROM build then only packages it.
KLOG=~/sargo-bpf-test/logs/kernel-build.log
step "2/6 build the kernel (log: $KLOG) and test it on the phones"
bash "$HERE/kbuild.sh" --rom > "$KLOG" 2>&1 || { tail -20 "$KLOG"; stop "kernel build failed (log: $KLOG)"; }
KSUM=$(sha256sum < "$OUT/obj/KERNEL_OBJ/arch/arm64/boot/Image.lz4")
[ "$(adb devices | grep -c 'device$')" = 1 ] || stop "no phone on adb: the kernel is built but not tested"
# Before the ROM build, so that a kernel that does not boot costs minutes (2026-12-23: 86 minutes).
if [ "$KSUM" = "$(cat ~/sargo-bpf-test/last-pass.sha256 2>/dev/null)" ]; then
  echo "this kernel image has passed the test already"
  git -C "$SRC" push -q origin main || stop "push failed"
else
  bash "$HERE/sargo-test.sh" --no-build --push || stop "the test failed (report above); no ROM built"
fi
R=$(awk -F'\t' -v k="$(git -C "$SRC" rev-parse --short=12 "$KC")" '$2 == k && $3 == "PASS"' "$HERE/boot-test/results.tsv" | tail -1)
[ -n "$R" ] || stop "no PASS for $KC in results.tsv"

step "3/6 build the ROM (log: $LOG)"
( set +eu +o pipefail
  source build/envsetup.sh
  lunch lineage_sargo cp2a userdebug && m bacon -j"$(nproc)" ) > "$LOG" 2>&1
grep -q '#### build completed successfully' "$LOG" || { tail -30 "$LOG"; stop "ROM build failed (log: $LOG)"; }
[ "$(git -C "$T/kernel/google/msm-4.9" rev-parse HEAD)" = "$KC" ] || stop "the ROM's kernel checkout moved during the build"
[ "$(sha256sum < "$OUT/obj/KERNEL_OBJ/arch/arm64/boot/Image.lz4")" = "$KSUM" ] \
  || stop "the ROM build relinked the kernel, so the ROM's kernel is not the tested one; its settings and kbuild.sh's differ (compare the .cmd files)"

# The kernel test boots the new kernel on each phone's installed system; this installs the whole
# build on this machine's phone and boots it (20261118-1835 passed the test and did not boot).
step "4/6 install the ROM on this machine's phone and boot it"
bash "$HERE/phone-install-24.sh" --boot-only "$OUT/lineage_sargo-ota.zip" \
  || stop "the ROM did not boot on the phone (above); nothing published"

step "5/6 publish $TAG"
mkdir -p "$DIR"
cp "$OUT/lineage_sargo-ota.zip" "$DIR/lineage-24.0-$DATE-UNOFFICIAL-sargo.zip"
cp "$OUT"/{boot,dtbo,vbmeta}.img "$DIR/"
cp .repo/local_manifests/sargo.xml "$DIR/local_manifest-sargo.xml"
(cd "$DIR" && sha256sum * > SHA256SUMS.tmp && mv SHA256SUMS.tmp SHA256SUMS)
NOTES="Kernel $(cut -f2 <<< "$R") ($KC on GitHub main): sargo-test $(cut -f3 <<< "$R") on $(cut -f1 <<< "$R"), RAM-booted on a Pixel 3a.
Installed and booted on a phone before publishing (without GApps); \`sargo install\` marks it Latest when its hardware check passes."
gh release create "$TAG" "$DIR"/* -R "$REPO" --prerelease \
  --title "LineageOS 24.0 for Pixel 3a (sargo), $DATE" --notes "$NOTES"
mv "$STATE_FILE.new" "$STATE_FILE"
echo "published: https://github.com/$REPO/releases/tag/$TAG"
# Published builds can be downloaded again: keep the newest three here.
ls -d ~/sargo-bpf-test/build-24.0-????????-???? | sort | head -n -3 | xargs -r rm -rf

step "6/6 install it on every phone in phones.conf"
bash "$HERE/phone-install-24.sh" --all "$TAG" \
  || echo "not installed on every phone (above): run sargo-install $TAG there"   # by tag: the release list lags a new release
step "done: https://github.com/$REPO/releases/tag/$TAG"
