#!/usr/bin/env bash
# shellcheck shell=bash
# Test harness. Sourced by tests/test_*.sh.

CP_T_PASS=0
CP_T_FAIL=0
CP_T_NAME="$(basename "${0}")"

cp_t_setup() {
  CP_T_TMP="$(mktemp -d "${TMPDIR:-/tmp}/cptest.XXXXXX")"
  # Physical path: on macOS mktemp hands back /var/... while pwd -P reports
  # /private/var/... . Production always stores normalised paths (pin and rule
  # both run them through cp_path_normalize), so fixtures must too.
  CP_T_TMP="$(cd "$CP_T_TMP" && pwd -P)"
  CP_T_HOME="$CP_T_TMP/home"
  mkdir -p "$CP_T_HOME" "$CP_T_TMP/bin"
  export HOME="$CP_T_HOME"
  export CPROF_CONFIG="$CP_T_TMP/config.json"
  export CPROF_STATE_DIR="$CP_T_TMP/state"
  export CP_CLAUDE_BIN="$CP_T_TMP/bin/claude"
  export CP_SECURITY_BIN="$CP_T_TMP/bin/security"
  export CP_CURL_BIN="$CP_T_TMP/bin/curl"
  unset CLAUDE_PROFILE
  unset CLAUDE_CONFIG_DIR
  # Usage and fallback controls a developer's shell may carry must not leak
  # into the fixtures (CPROF_NO_USAGE=1 would silently skip every fetch).
  unset CPROF_NO_USAGE CP_USAGE_URL CPROF_FALLBACK_THRESHOLD
  # The version-skew seam: a developer's shell must not decide which cprof the
  # fixtures compare against.
  unset CP_CPROF_BIN
  # Same for the update check. Left on, it is harmless here -- CP_CURL_BIN
  # points at a stub that does not exist until a test writes one, so the fetch
  # fails and the check stays silent -- but a developer's CPROF_NO_UPDATE_CHECK
  # would then hide a regression in the tests that do write one.
  unset CPROF_NO_UPDATE_CHECK CP_UPDATE_URL
  # The agents clock seam: a developer's shell must not pin "now" for the fixtures.
  unset CP_AGENTS_NOW
  # The credential-store seam. Fixtures default to the macOS keychain, backed
  # by the CP_SECURITY_BIN stub, so those paths run on every host; the Linux
  # file store is exercised by tests that set CP_OS=Linux themselves.
  export CP_OS=Darwin
  # The config panel seams: a developer's shell must not pick the fzf binary or
  # pretend to a terminal for the fixtures.
  unset CP_FZF_BIN CP_PANEL_ASSUME_TTY
}

cp_t_teardown() {
  case "$CP_T_TMP" in
    /*/cptest.*) rm -rf "$CP_T_TMP" ;;
    *) printf 'refusing to remove suspicious tmp: %s\n' "$CP_T_TMP" >&2 ;;
  esac
}

cp_t_write_config() {
  mkdir -p "$(dirname "$CPROF_CONFIG")"
  cat > "$CPROF_CONFIG"
}

assert_eq() {
  if [ "$1" = "$2" ]; then
    CP_T_PASS=$((CP_T_PASS + 1))
    printf '  ok   %s\n' "$3"
  else
    CP_T_FAIL=$((CP_T_FAIL + 1))
    printf '  FAIL %s\n    expected: [%s]\n    actual:   [%s]\n' "$3" "$1" "$2"
  fi
}

assert_ok() {
  if "$@" >/dev/null 2>&1; then
    CP_T_PASS=$((CP_T_PASS + 1))
    printf '  ok   %s\n' "$*"
  else
    CP_T_FAIL=$((CP_T_FAIL + 1))
    printf '  FAIL %s (expected success)\n' "$*"
  fi
}

assert_fail() {
  if "$@" >/dev/null 2>&1; then
    CP_T_FAIL=$((CP_T_FAIL + 1))
    printf '  FAIL %s (expected failure)\n' "$*"
  else
    CP_T_PASS=$((CP_T_PASS + 1))
    printf '  ok   %s (failed as expected)\n' "$*"
  fi
}

# Portable fixture helpers. The suite runs on macOS (BSD userland) in CI and on
# Linux (GNU userland); each probes the tool rather than the OS name. GNU stat
# accepts -f too (filesystem info) and exits 0, so -c is always tried first.

# cp_t_mode <path> -> octal permission bits, e.g. 600.
cp_t_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null
}

# cp_t_birth <path> -> birth time in epoch seconds, with the macOS rule that
# birth is never later than mtime (see cp_stat_agents in lib/platform.sh).
cp_t_birth() {
  local b m
  if b="$(stat -c '%W' "$1" 2>/dev/null)"; then
    m="$(stat -c '%Y' "$1")"
    case "$b" in ''|*[!0-9]*|0) b="$m" ;; esac
    [ "$b" -gt "$m" ] && b="$m"
    printf '%s\n' "$b"
  else
    stat -f '%B' "$1"
  fi
}

# cp_t_date <epoch> <+format> -> the epoch formatted in the local zone (prefix
# TZ=UTC for UTC).
cp_t_date() {
  date -d "@$1" "$2" 2>/dev/null || date -r "$1" "$2"
}

# cp_t_birth_backdates -> true where setting a file's mtime into the past
# drags its birth time back too (APFS). Linux keeps the real creation time, so
# fixtures that age a file to plant an old birth cannot do it there.
cp_t_birth_backdates() {
  local f="$CP_T_TMP/.birth-probe" past
  : > "$f"
  past="$(( $(date +%s) - 3600 ))"
  touch -t "$(cp_t_date "$past" '+%Y%m%d%H%M.%S')" "$f"
  touch "$f"
  [ "$(cp_t_birth "$f")" -le "$past" ]
}

# Immutable file flags (chflags uchg) exist on macOS and the BSDs only; Linux
# has chattr +i, but it needs root. Tests that need a write to fail on a path
# the writer could otherwise chmod back check this first.
cp_t_has_file_flags() {
  command -v chflags >/dev/null 2>&1
}

cp_t_skip() {
  printf '  skip %s\n' "$1"
}

cp_t_summary() {
  printf '%s: %d passed, %d failed\n' "$CP_T_NAME" "$CP_T_PASS" "$CP_T_FAIL"
  [ "$CP_T_FAIL" -eq 0 ]
}
