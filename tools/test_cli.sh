#!/usr/bin/env bash
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/bin/lumen"
TEST_TMP="$(mktemp -d)"
FIRST_PID=""
FAILURES=0

cleanup() {
  if [ -n "$FIRST_PID" ] && kill -0 "$FIRST_PID" 2>/dev/null; then
    kill -TERM "$FIRST_PID" 2>/dev/null || true
    wait "$FIRST_PID" 2>/dev/null || true
  fi
  rm -rf "$TEST_TMP"
}
trap cleanup EXIT

mkdir -p "$TEST_TMP/lua" "$TEST_TMP/runtime" \
  "$TEST_TMP/runtime-first" "$TEST_TMP/runtime-second"
printf '%s\n' \
  'local marker = assert(os.getenv("LUMEN_BOOT_MARKER"), "missing marker")' \
  'local file = assert(io.open(marker, "w"))' \
  'file:write("booted\n"); file:close()' \
  'if os.getenv("LUMEN_THEME_PRELOAD_ONLY") == "1" then os.exit(10) end' \
  'require("socket").sleep(5)' \
  > "$TEST_TMP/lua/boot.lua"

fail() { printf 'not ok: %s\n' "$1"; FAILURES=$((FAILURES + 1)); }
pass() { printf 'ok: %s\n' "$1"; }

HELP_MARKER="$TEST_TMP/help-booted"
HELP_OUTPUT="$(LUMEN_LUA_DIR="$TEST_TMP/lua" \
  LUMEN_BOOT_MARKER="$HELP_MARKER" XDG_RUNTIME_DIR="$TEST_TMP/runtime" \
  timeout 1 "$BIN" --help 2>&1)"
HELP_STATUS=$?
if [ "$HELP_STATUS" -eq 0 ] && [[ "$HELP_OUTPUT" == *"Usage:"* ]] \
    && [ ! -e "$HELP_MARKER" ]; then
  pass "--help prints usage without starting Lumen"
else
  fail "--help must exit before loading boot.lua (status=$HELP_STATUS)"
fi

BAD_MARKER="$TEST_TMP/bad-booted"
BAD_OUTPUT="$(LUMEN_LUA_DIR="$TEST_TMP/lua" \
  LUMEN_BOOT_MARKER="$BAD_MARKER" XDG_RUNTIME_DIR="$TEST_TMP/runtime" \
  timeout 1 "$BIN" --not-a-real-option 2>&1)"
BAD_STATUS=$?
if [ "$BAD_STATUS" -eq 2 ] && [[ "$BAD_OUTPUT" == *"Usage:"* ]] \
    && [ ! -e "$BAD_MARKER" ]; then
  pass "unknown options are rejected without starting Lumen"
else
  fail "unknown options must exit 2 before loading boot.lua (status=$BAD_STATUS)"
fi

FIRST_MARKER="$TEST_TMP/first-booted"
SECOND_MARKER="$TEST_TMP/second-booted"
LOCK_FILE="$TEST_TMP/lumen.lock"
LUMEN_LUA_DIR="$TEST_TMP/lua" LUMEN_BOOT_MARKER="$FIRST_MARKER" \
  LUMEN_SINGLETON_LOCK="$LOCK_FILE" \
  XDG_RUNTIME_DIR="$TEST_TMP/runtime-first" "$BIN" \
  > "$TEST_TMP/first.out" 2>&1 &
FIRST_PID=$!

for _ in $(seq 1 100); do
  [ -e "$FIRST_MARKER" ] && break
  kill -0 "$FIRST_PID" 2>/dev/null || break
  sleep 0.01
done

SECOND_OUTPUT="$(LUMEN_LUA_DIR="$TEST_TMP/lua" \
  LUMEN_BOOT_MARKER="$SECOND_MARKER" LUMEN_SINGLETON_LOCK="$LOCK_FILE" \
  XDG_RUNTIME_DIR="$TEST_TMP/runtime-second" \
  timeout 1 "$BIN" 2>&1)"
SECOND_STATUS=$?
if [ -e "$FIRST_MARKER" ] && [ "$SECOND_STATUS" -eq 0 ] \
    && [[ "$SECOND_OUTPUT" == *"already running"* ]] \
    && [ ! -e "$SECOND_MARKER" ]; then
  pass "a second Lumen instance exits even with a different runtime environment"
else
  fail "a second instance must not reach boot.lua (status=$SECOND_STATUS)"
fi

# Regression: LUMEN_THEME_PRELOAD_ONLY=1 must bypass the singleton lock so a
# quick Steam restart inside the running sidecar's grace window still cleans
# steamui/index.html and returns the theme exit code.
PRELOAD_MARKER="$TEST_TMP/preload-booted"
LUMEN_THEME_PRELOAD_ONLY=1 LUMEN_LUA_DIR="$TEST_TMP/lua" \
  LUMEN_BOOT_MARKER="$PRELOAD_MARKER" LUMEN_SINGLETON_LOCK="$LOCK_FILE" \
  timeout 1 "$BIN" > "$TEST_TMP/preload.out" 2>&1
PRELOAD_STATUS=$?
if [ -e "$PRELOAD_MARKER" ] && [ "$PRELOAD_STATUS" -eq 10 ]; then
  pass "LUMEN_THEME_PRELOAD_ONLY=1 runs even while singleton lock is held"
else
  fail "LUMEN_THEME_PRELOAD_ONLY=1 must not be blocked by singleton lock (status=$PRELOAD_STATUS)"
fi

# Regression: __lumen_reexec releases the singleton lock and execs a fresh image
# in place so updating on-disk Lua files across a Steam restart never orphans Steam.
REEXEC_DIR="$TEST_TMP/reexec-lua"
REEXEC_LOCK="$TEST_TMP/reexec.lock"
REEXEC_LOG="$TEST_TMP/reexec.log"
mkdir -p "$REEXEC_DIR"
cat > "$REEXEC_DIR/boot.lua" <<'EOF'
local log = os.getenv("LUMEN_REEXEC_LOG")
local marker = os.getenv("LUMEN_REEXEC_DONE")
local f = assert(io.open(log, "a"))
if io.open(marker, "r") then
  f:write("second\n")
  f:close()
  os.exit(0)
end
f:write("first\n")
f:close()
local m = assert(io.open(marker, "w"))
m:write("1")
m:close()
assert(type(__lumen_reexec) == "function", "__lumen_reexec missing")
local ok, err = __lumen_reexec()
error("reexec failed: " .. tostring(err or ok))
EOF
LUMEN_LUA_DIR="$REEXEC_DIR" LUMEN_SINGLETON_LOCK="$REEXEC_LOCK" \
  LUMEN_REEXEC_LOG="$REEXEC_LOG" LUMEN_REEXEC_DONE="$TEST_TMP/reexec.done" \
  timeout 2 "$BIN" > "$TEST_TMP/reexec.out" 2>&1
REEXEC_STATUS=$?
REEXEC_LINES="$(tr '\n' ',' < "$REEXEC_LOG" 2>/dev/null || true)"
if [ "$REEXEC_STATUS" -eq 0 ] && [ "$REEXEC_LINES" = "first,second," ]; then
  pass "__lumen_reexec replaces the sidecar in place and re-acquires the lock"
else
  fail "__lumen_reexec failed (status=$REEXEC_STATUS, log=$REEXEC_LINES)"
fi

if [ "$FAILURES" -ne 0 ]; then
  printf 'test_cli: %d failed\n' "$FAILURES"
  exit 1
fi
printf 'test_cli: ALL PASS\n'
