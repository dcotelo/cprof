#!/usr/bin/env bash
# shellcheck shell=bash
# Platform seams: everything that differs between macOS (BSD userland, the
# login keychain) and Linux (GNU userland, credentials in a file) lives here,
# so the rest of the code asks a question instead of guessing an OS.
#
# Two kinds of difference, decided two different ways:
#   - Tool dialects (date, stat, sha256) are probed from the tool itself, never
#     inferred from the OS name: a Mac with GNU coreutils first on PATH, or a
#     Linux box with busybox, gets whatever its tools actually speak.
#   - Where Claude Code keeps credentials is a property of the OS it runs on,
#     so that one follows CP_OS (default: uname -s), read at call time so a
#     test can exercise either store on any host.

# cp_uses_keychain -> true on macOS. Claude Code on Linux writes
# $CLAUDE_CONFIG_DIR/.credentials.json (~/.claude/.credentials.json with no
# CLAUDE_CONFIG_DIR) and never touches a keychain.
cp_uses_keychain() {
  [ "${CP_OS:-$(uname -s 2>/dev/null)}" = Darwin ]
}

# cp_native_dir -> the config directory Claude Code uses when CLAUDE_CONFIG_DIR
# is unset.
cp_native_dir() {
  printf '%s/.claude\n' "$HOME"
}

# cp_sha256 -> hex digest of stdin. sha256sum is coreutils; shasum ships with
# macOS and with perl on most Linux distributions. Either prints the digest
# first.
cp_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  else
    shasum -a 256 | cut -d' ' -f1
  fi
}

# Which date(1) dialect is here: "gnu" (date -d) or "bsd" (date -j -f), probed
# once and cached for the life of the process.
CP_DATE_DIALECT=''
cp_date_dialect() {
  if [ -z "$CP_DATE_DIALECT" ]; then
    if command date -d '@0' +%s >/dev/null 2>&1; then
      CP_DATE_DIALECT='gnu'
    else
      CP_DATE_DIALECT='bsd'
    fi
  fi
  printf '%s\n' "$CP_DATE_DIALECT"
}

# cp_epoch_utc <YYYY-MM-DDTHH:MM:SS> -> seconds since the epoch, reading the
# wall clock as UTC. No fraction, no zone: callers strip both first.
cp_epoch_utc() {
  case "${1:-}" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]) ;;
    *) return 1 ;;
  esac
  if [ "$(cp_date_dialect)" = gnu ]; then
    TZ=UTC date -d "${1%T*} ${1#*T}" +%s 2>/dev/null
  else
    TZ=UTC date -j -f '%Y-%m-%dT%H:%M:%S' "$1" +%s 2>/dev/null
  fi
}

# cp_epoch_fmt <epoch> <+format> -> the epoch formatted in the local zone.
# GNU date takes -d @<epoch>; BSD date takes -r <epoch>, which GNU reads as a
# reference file instead.
cp_epoch_fmt() {
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
  if [ "$(cp_date_dialect)" = gnu ]; then
    date -d "@$1" "$2" 2>/dev/null
  else
    date -r "$1" "$2" 2>/dev/null
  fi
}

# Which stat(1) dialect is here: "gnu" (stat -c) or "bsd" (stat -f).
# The probe runs the binary with `command`, past any shell function of the
# same name: a wrapper that pipes stat through a filter exits 0 whatever stat
# said, and would read as GNU on a Mac.
CP_STAT_DIALECT=''
cp_stat_dialect() {
  if [ -z "$CP_STAT_DIALECT" ]; then
    if command stat -c '%s' / >/dev/null 2>&1; then
      CP_STAT_DIALECT='gnu'
    else
      CP_STAT_DIALECT='bsd'
    fi
  fi
  printf '%s\n' "$CP_STAT_DIALECT"
}

# cp_stat_agents <file>... -> one "path<TAB>birth<TAB>mtime<TAB>size" line per
# file that exists; missing files are skipped silently. Birth follows macOS
# semantics on both: APFS moves the birth time back whenever the mtime is set
# earlier than it, so birth is never later than mtime. Linux keeps the two
# apart, so GNU output is clamped to min(birth, mtime). Where the filesystem
# records no birth at all GNU stat says 0 (or "-"); that becomes 0, the
# "unknown" cp_agents_rows already falls back from.
cp_stat_agents() {
  local tab
  tab="$(printf '\t')"
  if [ "$(cp_stat_dialect)" = gnu ]; then
    stat -c "%n${tab}%W${tab}%Y${tab}%s" "$@" 2>/dev/null \
      | awk -F '\t' 'BEGIN { OFS = "\t" }
          NF == 4 {
            if ($2 !~ /^[0-9]+$/) $2 = 0
            else if ($2 + 0 > $3 + 0) $2 = $3
            print
          }'
  else
    stat -f "%N${tab}%B${tab}%m${tab}%z" "$@" 2>/dev/null
  fi
}

# cp_file_mode <file> -> octal permission bits, e.g. 600.
cp_file_mode() {
  if [ "$(cp_stat_dialect)" = gnu ]; then
    stat -c '%a' "$1" 2>/dev/null
  else
    stat -f '%Lp' "$1" 2>/dev/null
  fi
}
