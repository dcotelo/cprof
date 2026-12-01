#!/usr/bin/env bash
# The Linux credential store and the platform seams in lib/platform.sh. Claude
# Code on Linux keeps credentials in <config dir>/.credentials.json, with
# ~/.claude for a native profile, and has no keychain. Every case runs on any
# host: CP_OS picks the store, and the tool dialects are probed.
set -u
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"
cp_t_setup
trap cp_t_teardown EXIT
LIBDIR="$(cd "$(dirname "$0")/../scripts/lib" && pwd -P)"
# shellcheck source=../scripts/lib/config.sh
. "$LIBDIR/config.sh"
# shellcheck source=../scripts/lib/resolve.sh
. "$LIBDIR/resolve.sh"
# shellcheck source=../scripts/lib/profiles.sh
. "$LIBDIR/profiles.sh"
# shellcheck source=../scripts/lib/auth.sh
. "$LIBDIR/auth.sh"
# shellcheck source=../scripts/lib/output.sh
. "$LIBDIR/output.sh"
# shellcheck source=../scripts/lib/color.sh
. "$LIBDIR/color.sh"
# shellcheck source=../scripts/lib/usage.sh
. "$LIBDIR/usage.sh"
CLI="$(cd "$(dirname "$0")/.." && pwd -P)/scripts/cprof"

# --- platform seams ----------------------------------------------------------
assert_eq '1893456000' "$(cp_epoch_utc 2030-01-01T00:00:00)" 'cp_epoch_utc reads the wall clock as UTC'
assert_eq '1893456000' "$(TZ=Asia/Tokyo cp_epoch_utc 2030-01-01T00:00:00)" 'cp_epoch_utc ignores the local zone'
assert_fail cp_epoch_utc 'soon'
assert_fail cp_epoch_utc '2030-01-01T00:00:00Z'
assert_eq '1893456000' "$(cp_time_epoch 2030-01-01T00:00:00.528+00:00)" \
  'cp_time_epoch: fraction and offset parse on this host'
assert_eq 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' \
  "$(printf abc | cp_sha256)" 'cp_sha256 prints the bare digest'

f="$CP_T_TMP/st.jsonl"; printf 'xyz' > "$f"
touch -t "$(cp_t_date 1893456000 '+%Y%m%d%H%M.%S')" "$f"
line="$(cp_stat_agents "$f" "$CP_T_TMP/missing.jsonl")"
assert_eq "$f" "$(printf '%s' "$line" | cut -f1)" 'cp_stat_agents: path first, missing files skipped'
assert_eq '1893456000' "$(printf '%s' "$line" | cut -f3)" 'cp_stat_agents: mtime'
assert_eq '3' "$(printf '%s' "$line" | cut -f4)" 'cp_stat_agents: size'
b="$(printf '%s' "$line" | cut -f2)"
assert_eq 'true' "$( { [ "$b" -eq 0 ] || [ "$b" -le 1893456000 ]; } && echo true)" \
  'cp_stat_agents: birth is unknown (0) or never later than mtime'
chmod 640 "$f"
assert_eq '640' "$(cp_file_mode "$f")" 'cp_file_mode prints octal bits'

# --- store selection ---------------------------------------------------------
assert_ok env CP_OS=Darwin bash -c ". '$LIBDIR/platform.sh'; cp_uses_keychain"
assert_fail env CP_OS=Linux bash -c ". '$LIBDIR/platform.sh'; cp_uses_keychain"
CP_OS=Linux

# A security stub that logs every call: on Linux it must never run.
cat > "$CP_SECURITY_BIN" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CP_T_TMP/security-calls"
printf 'KEYCHAIN-BLOB'
STUB
chmod +x "$CP_SECURITY_BIN"
no_security() { [ -f "$CP_T_TMP/security-calls" ] && echo true || echo false; }
# has <text> <needle> -> true, or the text itself so a failure shows it. A
# function, not an inline case: bash 3.2 closes $( ) at a case pattern's ")".
has() { case "$1" in *"$2"*) echo true ;; *) printf '%s\n' "$1" ;; esac; }

mkdir -p "$CP_T_TMP/p" "$HOME/.claude"
cp_t_write_config <<JSON
{"default":"work","profiles":[{"name":"work","native":true},{"name":"personal","dir":"$CP_T_TMP/p"}],
 "rules":[],"repos":{}}
JSON
CFG="$(cp_config_read)"

assert_eq "$HOME/.claude/.credentials.json" "$(cp_creds_file "$CFG" work)" \
  'Linux: a native profile reads ~/.claude/.credentials.json'
assert_eq "$CP_T_TMP/p/.credentials.json" "$(cp_creds_file "$CFG" personal)" \
  'Linux: a config-dir profile reads its own .credentials.json'
assert_eq '' "$(CP_OS=Darwin cp_creds_file "$CFG" work)" \
  'macOS: a native profile has no credentials file (bare keychain item)'

printf '{"claudeAiOauth":{"accessToken":"tok-native"}}' > "$HOME/.claude/.credentials.json"
assert_eq 'tok-native' "$(cp_creds_read "$CFG" work | jq -r .claudeAiOauth.accessToken)" \
  'Linux: native credentials come from the file'
assert_eq '' "$(cp_creds_read "$CFG" personal)" 'Linux: no file means no credentials, no keychain fallback'

assert_eq '' "$(cp_keychain_read)" 'Linux: a keychain read is empty'
assert_fail cp_keychain_read
cp_keychain_status 'Claude Code-credentials'
assert_eq '1' "$?" 'Linux: every keychain item reads as absent'
assert_fail cp_keychain_write 'x'
assert_fail cp_keychain_create 'x' 'svc'
assert_fail cp_keychain_delete 'svc'
assert_eq 'false' "$(no_security)" 'Linux: security is never invoked'

# --- which labels the native store -------------------------------------------
out="$(cd "$CP_T_TMP" && CP_OS=Linux NO_COLOR=1 "$CLI" which)"
assert_eq 'true' "$(has "$out" 'native (file)')" \
  'Linux: which says native (file)'
out="$(cd "$CP_T_TMP" && CP_OS=Darwin NO_COLOR=1 "$CLI" which)"
assert_eq 'true' "$(has "$out" 'native (keychain)')" \
  'macOS: which says native (keychain)'
rm -f "$CP_T_TMP/security-calls"

# --- usage for a native profile authenticates with the file's token ----------
cat > "$CP_CURL_BIN" <<STUB
#!/usr/bin/env bash
cat > "$CP_T_TMP/curl-config"
printf '%s\n' '{"five_hour":{"utilization":42,"resets_at":"2030-01-01T18:30:00Z"},"seven_day":{"utilization":18,"resets_at":"2030-01-05T00:00:00Z"},"limits":[]}'
STUB
chmod +x "$CP_CURL_BIN"
out="$(cp_usage_fetch "$CFG" work)"
assert_eq '42' "$(cp_usage_pct "$out" five_hour)" 'Linux: native usage is fetched'
assert_eq 'true' "$(grep -q 'Bearer tok-native' "$CP_T_TMP/curl-config" && echo true || echo false)" \
  'Linux: the fetch authenticates with the native file token'
assert_eq 'false' "$(no_security)" 'Linux: usage never invokes security'

# --- login guards ~/.claude/.credentials.json --------------------------------
export CP_T_NATIVE="$HOME/.claude/.credentials.json"
cat > "$CP_CLAUDE_BIN" <<'STUB'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  'auth login')
    printf '{"claudeAiOauth":{"accessToken":"new"}}' > "$CLAUDE_CONFIG_DIR/.credentials.json"
    exit 0 ;;
  'auth status')
    [ -f "$CLAUDE_CONFIG_DIR/.credentials.json" ] || { printf '{"loggedIn":false}\n'; exit 0; }
    printf '{"loggedIn":true}\n'; exit 0 ;;
esac
exit 1
STUB
chmod +x "$CP_CLAUDE_BIN"
assert_ok env CP_OS=Linux "$CLI" login personal
assert_eq '{"claudeAiOauth":{"accessToken":"tok-native"}}' "$(cat "$CP_T_NATIVE")" \
  'Linux: a well-behaved login leaves the native file alone'
assert_eq '600' "$(cp_t_mode "$CP_T_TMP/p/.credentials.json")" 'Linux: the profile credentials are mode 600'

# A Claude Code that ignores CLAUDE_CONFIG_DIR writes the native file instead.
rm -f "$CP_T_TMP/p/.credentials.json"
cat > "$CP_CLAUDE_BIN" <<'STUB'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  'auth login') printf '{"claudeAiOauth":{"accessToken":"hijack"}}' > "$CP_T_NATIVE"; exit 0 ;;
  'auth status') printf '{"loggedIn":false}\n'; exit 0 ;;
esac
exit 1
STUB
err="$(CP_OS=Linux "$CLI" login personal 2>&1 >/dev/null)"; rc=$?
assert_eq '1' "$rc" 'Linux: a login that hits the native file fails'
assert_eq '{"claudeAiOauth":{"accessToken":"tok-native"}}' "$(cat "$CP_T_NATIVE")" \
  'Linux: the native file is restored'
assert_eq '600' "$(cp_t_mode "$CP_T_NATIVE")" 'Linux: the restored native file is mode 600'
assert_eq 'true' "$(has "$err" '.claude/.credentials.json instead of the profile directory')" \
  'Linux: the warning names the native file'
assert_eq 'false' "$(no_security)" 'Linux: login never invokes security'

cp_t_summary
