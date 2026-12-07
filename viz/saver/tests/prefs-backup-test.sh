#!/bin/bash
# Checks prefs-backup.sh on scratch domains only (never dev.delamain.saver): bash prefs-backup-test.sh
. "$(dirname "$0")/prefs-backup.sh"
dom=dev.delamain.saver.restoretest; tmp=$(mktemp -d); file=$tmp/scratch-container   # a plist path domain, like the container one
fail=0; ok() { [ "$2" = "$3" ] || { echo "FAIL $1: got [$2] want [$3]"; fail=1; }; echo "ok   $1"; }
snap() { defaults read "$1" 2>/dev/null | grep -v '^$' | sort | tr -d '\n'; }
old_restore() { defaults import "$1" "$2"; }   # the previous merge-only code
cleanup() { defaults delete $dom 2>/dev/null; rm -rf "$tmp"; }; trap cleanup EXIT; cleanup; mkdir -p "$tmp/bak"

for d in $dom "$file"; do
  n=$(basename "$d")
  # positive: keys A,B; run adds scene, changes A
  defaults write "$d" A -string a1; defaults write "$d" B -int 2; before=$(snap "$d")
  prefs_backup "$d" "$tmp/bak/$n.plist"; defaults write "$d" scene -string static; defaults write "$d" A -string changed
  prefs_restore "$d" "$tmp/bak/$n.plist"; ok "positive $n: exactly the backup" "$(snap "$d")" "$before"
  ok "positive $n: scene gone" "$(defaults read "$d" scene 2>&1 | grep -c 'does not exist')" 1
  # negative: old merge code leaves scene
  defaults write "$d" scene -string static; old_restore "$d" "$tmp/bak/$n.plist"
  [ "$(snap "$d")" != "$before" ] && echo "ok   negative $n: old merge code leaves the added key (restore differs from backup)" || { echo "FAIL negative $n: old code restored exactly"; fail=1; }
  # absent domain
  defaults delete "$d" 2>/dev/null; prefs_backup "$d" "$tmp/bak/$n.absent.plist"
  defaults write "$d" scene -string static; defaults write "$d" A -string x
  prefs_restore "$d" "$tmp/bak/$n.absent.plist"; defaults read "$d" >/dev/null 2>&1; ok "absent $n: domain gone" "$?" 1
done
[ $fail = 0 ] && echo PASS || { echo FAILED; exit 1; }
