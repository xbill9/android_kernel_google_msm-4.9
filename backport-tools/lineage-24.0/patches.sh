#!/bin/bash
# Our changes to LineageOS projects, kept as patches/<project path>/*.patch and applied on top of
# the LineageOS commit repo checks out. Used by sargo update; by hand only for "save".
#
#   patches.sh save <path>   write the commits made in <path> of the ROM tree to patches/<path>/
#   patches.sh check         before repo sync, which discards local commits: stop if there is work
#                            in a patched project that is not saved
#   patches.sh apply         after repo sync: apply every patch. A conflict leaves that project at
#                            the LineageOS commit and fails
#
# repo sync puts back the unpatched files each time, so check notes the patched files' times and
# apply restores them where the content is the same: otherwise every update would recompile them.
set -u
HERE=$(dirname "$(readlink -f "$0")")
T=${TREE:-$HOME/android/lineage-24.0}
UP=refs/remotes/m/lineage-24.0      # the commit repo checked out
BASE=refs/sargo/base                # the LineageOS commit the patches were applied to
DONE=refs/sargo/patched             # the result

g() { git -C "$T/$p" "$@"; }
ref() { g rev-parse -q --verify "$1^{commit}"; }
projects() { (cd "$HERE/patches" && find . -name '*.patch' -printf '%h\n' | sed 's|^\./||' | sort -u); }
patched_files() { g diff --name-only --diff-filter=d "$BASE" "$DONE"; }

rc=0
case ${1:-} in
save)
  p=${2:?"path of the project, e.g. vendor/apn"}; p=${p%/}
  [ -z "$(g status --porcelain)" ] || { echo "$p: commit the changes first"; exit 1; }
  base=$(ref $BASE || ref $UP) || { echo "$p: not a synced project"; exit 1; }
  g merge-base --is-ancestor "$base" HEAD || { echo "$p: HEAD is not on top of $base"; exit 1; }
  rm -f "$HERE/patches/$p"/*.patch; mkdir -p "$HERE/patches/$p"
  g format-patch -q -N --zero-commit --no-signature --full-index --binary -o "$HERE/patches/$p" "$base"..HEAD
  g update-ref $BASE "$base"; g update-ref $DONE HEAD
  echo "$p: $(find "$HERE/patches/$p" -name '*.patch' | wc -l) patches saved; commit them in this repository"
  ;;
check)
  for p in $(projects); do
    [ -d "$T/$p" ] || continue      # first sync
    head=$(ref HEAD) || continue
    if [ -n "$(g status --porcelain --untracked-files=no)" ]; then
      echo "$p: uncommitted changes; commit them, then: patches.sh save $p"; rc=1
    elif [ "$head" = "$(ref $DONE)" ]; then
      patched_files | while IFS= read -r f; do
        printf '%s\t%s\t%s\n' "$(stat -c %.9Y "$T/$p/$f")" "$(g rev-parse "HEAD:$f")" "$f"
      done > "$(g rev-parse --absolute-git-dir)/sargo-times"
    elif [ "$head" != "$(ref $UP)" ]; then
      echo "$p: commits that are not in patches/; run: patches.sh save $p"; rc=1
    fi
  done ;;
apply)
  for p in $(projects); do
    up=$(ref $UP) || { echo "$p: not synced"; rc=1; continue; }
    head=$(ref HEAD)
    if [ -n "$(g status --porcelain --untracked-files=no)" ] || { [ "$head" != "$up" ] && [ "$head" != "$(ref $DONE)" ]; }; then
      echo "$p: local changes that are not in patches/; run: patches.sh save $p"; rc=1; continue
    fi
    g checkout -q --detach "$up"
    # The author's date as the commit date gives the same commit ids on every run.
    if ! out=$(g -c user.name=xbill9 -c user.email=xbill9@gmail.com -c commit.gpgsign=false \
                 am -q -3 --committer-date-is-author-date "$HERE/patches/$p"/*.patch 2>&1); then
      echo "$out"; g am --abort; g checkout -q --detach "$up"
      echo "$p: a patch does not apply to $(g log -1 --format='%h %cs' "$up"). Fix it there (git am -3), then: patches.sh save $p"
      rc=1; continue
    fi
    g update-ref $BASE "$up"; g update-ref $DONE HEAD
    times=$(g rev-parse --absolute-git-dir)/sargo-times
    if [ -f "$times" ]; then
      while IFS=$'\t' read -r t blob f; do
        [ "$(g rev-parse -q --verify "HEAD:$f")" = "$blob" ] && touch -h -d "@$t" "$T/$p/$f"
      done < "$times"
      rm "$times"
    fi
    echo "$p: $(g rev-list --count "$up"..HEAD) patches on $(g log -1 --format='%h %cs' "$up")"
  done ;;
*) sed -n '2,12p' "$0"; exit 1 ;;
esac
exit $rc
