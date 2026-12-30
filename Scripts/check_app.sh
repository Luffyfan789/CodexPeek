#!/bin/zsh
# Exercise the packaged app against temporary accounts in a logged-in macOS session.
set -euo pipefail
cd "${0:A:h:h}"
APP="${1:-$PWD/.build/QuotaMile.app}"
APP="${APP:A}"
BIN="$APP/Contents/MacOS/CodexPeek"
[[ -x "$BIN" ]] || { print -u2 'Build the app first with ./Scripts/build_app.sh'; exit 1; }
codesign --verify --deep --strict "$APP"
cmp LICENSE "$APP/Contents/Resources/LICENSE"
[[ -s "$APP/Contents/Resources/AppIcon.icns" ]]
[[ $(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist") == io.github.Luffyfan789.CodexPeek ]]
[[ $(plutil -extract CFBundleDisplayName raw "$APP/Contents/Info.plist") == QuotaMile ]]
[[ $(plutil -extract CFBundleName raw "$APP/Contents/Info.plist") == QuotaMile ]]
ROOT=$(mktemp -d)
CHILD=""
cleanup() {
  if [[ -n "$CHILD" ]] && kill -0 "$CHILD" 2>/dev/null; then
    kill -TERM "$CHILD" 2>/dev/null || true
    wait "$CHILD" 2>/dev/null || true
  fi
  rm -rf "$ROOT"
}
trap cleanup EXIT
mkdir -p "$ROOT/.codex/sessions" "$ROOT/claude config"
export CODEXPEEK_TEST_ROOT="$ROOT"
export CODEX_HOME="$ROOT/.codex"
export CLAUDE_CONFIG_DIR="$ROOT/claude config"
export CODEX_CLI_PATH="$ROOT/mock-codex"
cat > "$CODEX_CLI_PATH" <<'MOCK'
#!/bin/sh
set -eu
[ "$CODEX_HOME" = "$CODEXPEEK_TEST_ROOT/.codex" ]
[ "$*" = 'app-server --listen stdio://' ]
while IFS= read -r request; do
  case "$request" in
    *'"id":1'*) printf '%s\n' '{"id":1,"result":{"userAgent":"test"}}' ;;
    *'"id":2'*) printf '%s\n' '{"id":2,"result":{"account":{"type":"chatgpt","email":"demo@example.com","planType":"plus"},"requiresOpenaiAuth":true}}' ;;
    *'"id":3'*) printf '%s\n' '{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":28,"windowDurationMins":300},"secondary":{"usedPercent":44,"windowDurationMins":10080},"planType":"plus"}}}' ;;
  esac
done
MOCK
chmod 700 "$CODEX_CLI_PATH"

# Run the normal startup path with a fake app-server. Stop only this child.
"$BIN" >"$ROOT/app.log" 2>&1 &
CHILD=$!
SNAPSHOT="$ROOT/CodexPeek Community/Snapshots/default.json"
for _ in {1..120}; do
  [[ -f "$SNAPSHOT" ]] && break
  kill -0 "$CHILD" 2>/dev/null || { cat "$ROOT/app.log" >&2; exit 1; }
  sleep 0.1
done
[[ -f "$SNAPSHOT" ]] || { cat "$ROOT/app.log" >&2; print -u2 'No fixture snapshot'; exit 1; }
[[ $(plutil -extract account.email raw "$SNAPSHOT") == demo@example.com ]]
[[ $(plutil -extract primary.usedPercent raw "$SNAPSHOT") == 28 ]]
[[ $(plutil -extract secondary.usedPercent raw "$SNAPSHOT") == 44 ]]
[[ $(stat -f %Lp "$SNAPSHOT") == 600 ]]
[[ ! -f "$ROOT/CodexPeek Community/model-prices.json" ]]
[[ ! -f "$CLAUDE_CONFIG_DIR/settings.json" ]]
kill -TERM "$CHILD"
wait "$CHILD" 2>/dev/null || true
CHILD=""
print 'Mock app-server and startup checks passed.'

# Exercise the opt-in Claude helper using a synthetic prior status line.
SETTINGS="$CLAUDE_CONFIG_DIR/settings.json"
printf '%s\n' '{"theme":"dark","statusLine":{"type":"command","command":"cat"}}' > "$SETTINGS"
cp "$SETTINGS" "$ROOT/before"
"$BIN" --setup-claude-statusline
cmp "$ROOT/before" "$SETTINGS.codexpeek-community-backup"
COMMAND=$(plutil -extract statusLine.command raw "$SETTINGS")
DATA='{"rate_limits":{"five_hour":{"used_percentage":25},"seven_day":{"used_percentage":37}},"prompt":"must not be saved"}'
[[ $(printf '%s' "$DATA" | /bin/sh -c "$COMMAND") == "$DATA" ]]
CACHE="$CLAUDE_CONFIG_DIR/codexpeek-community-usage.json"
[[ $(stat -f %Lp "$CACHE") == 600 ]]
if grep -q 'must not be saved' "$CACHE"; then exit 1; fi
[[ $(printf '%s' "$DATA" | "$BIN" --claude-statusline) == 'Claude • 5h: 75% left • 7d: 63% left' ]]
print 'Local status line and existing settings checks passed.'

# Launch via Finder's Launch Services path. This mode has no provider or settings callbacks.
open -n -W "$APP" --args --demo --demo-appearance light --capture-demo "$ROOT/screens"
for name in overview codex claude history; do
  [[ -s "$ROOT/screens/$name.png" ]] || { print -u2 "Missing $name view"; exit 1; }
done
open -n -W "$APP" --args --demo --demo-appearance dark --capture-demo "$ROOT/dark"
for name in overview codex claude history; do
  [[ -s "$ROOT/dark/$name.png" ]] || { print -u2 "Missing dark $name view"; exit 1; }
  if cmp -s "$ROOT/screens/$name.png" "$ROOT/dark/$name.png"; then
    print -u2 "Light and dark $name views are identical"
    exit 1
  fi
done
print 'Menu bar, provider tabs, refresh, and history passed in light and dark appearances.'
