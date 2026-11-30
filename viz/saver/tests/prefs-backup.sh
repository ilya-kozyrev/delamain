# Sourced by s1-verify.sh / s2-verify.sh: exact backup and restore of a preferences domain (a name or a plist path).
# `defaults import` only merges, so a key the run added would survive; restore deletes the domain first. A domain that
# did not exist is recorded as "<file>.absent" (`defaults export` of a missing domain writes an empty plist, not an error).
prefs_backup() { # <domain> <file>
  rm -f "$2" "$2.absent"
  if defaults read "$1" >/dev/null 2>&1; then defaults export "$1" "$2"; else : > "$2.absent"; fi
}
prefs_restore() { # <domain> <file>
  [ -f "$2" ] || [ -f "$2.absent" ] || return 0   # no backup recorded: leave the domain alone
  defaults delete "$1" >/dev/null 2>&1
  [ -f "$2" ] && defaults import "$1" "$2"
  return 0
}
