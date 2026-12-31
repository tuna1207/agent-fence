#!/bin/bash
# End-to-end test: real nono sandbox, fake agents, fake LiteLLM server, fake key.
# Leaves a small folder in $TMPDIR; macOS cleans it up.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(cd "$(mktemp -d)" && pwd -P)
trap 'kill "${server:-}" 2>/dev/null' EXIT
mkdir -p "$t/bin" "$t/project/bin" "$t/config/agent-fence"
fails=0
check() { if grep -qE -- "$3" "$2"; then echo "ok    $1"; else echo "FAIL  $1"; sed 's/^/      /' "$2"; fails=$((fails + 1)); fi; }

cat > "$t/server.mjs" <<'JS'
import http from "node:http";
const s = http.createServer((q, r) => { console.log(q.url, q.headers.authorization); r.end("reply"); });
s.listen(0, "127.0.0.1", () => console.log("port", s.address().port));
JS
node "$t/server.mjs" > "$t/server.log" & server=$!
for _ in $(seq 50); do grep -q '^port' "$t/server.log" && break; sleep 0.1; done
echo "http://127.0.0.1:$(awk '/^port/{print $2}' "$t/server.log")/v1" > "$t/config/agent-fence/url"

# The real key item opens a macOS prompt, so the tests read a fake key instead.
cat > "$t/bin/nono" <<SH
#!/bin/bash
for a in "\$@"; do case "\$a" in */profile.json) sed -i '' 's#keyring://agent-fence/litellm#env://TEST_KEY#' "\$a" ;; esac; done
exec "$(command -v nono)" "\$@"
SH
printf '#!/bin/bash\necho sk-real-fake\n' > "$t/bin/security"
cat > "$t/project/bin/pi" <<'SH'
#!/bin/bash
echo "args: $*"
echo "key: $LITELLM_API_KEY"
echo "call: $(curl -s -m 8 "$LITELLM_BASE_URL/models" -H "Authorization: Bearer $LITELLM_API_KEY")"
echo "env: $(cat .env .js.env 2>&1 | tr '\n' ' ')"
echo "example.com: $(curl -s -m 8 -o /dev/null -w '%{http_code}' https://example.com)"
echo "github.com: $(curl -s -m 8 -o /dev/null -w '%{http_code}' https://github.com)"
echo "keychains: $(ls ~/Library/Keychains 2>&1)"
exit 7
SH
cp "$t/project/bin/pi" "$t/project/bin/claude"
chmod +x "$t/bin/"* "$t/project/bin/"*
echo A=1 > "$t/project/.env"; echo B=2 > "$t/project/.js.env"
cd "$t/project" || exit 1
export XDG_CONFIG_HOME="$t/config" PATH="$t/bin:$t/project/bin:$PATH" LITELLM_API_KEY=sk-exported
fence() { local out=$1; shift; "$here/agent-fence" "$@" > "$t/$out" 2>&1 < /dev/null; echo "exit: $?" >> "$t/$out"; }

TEST_KEY=sk-real-fake fence default pi hello & a=$!
TEST_KEY=sk-real-fake fence strict --block-env --site example.org pi & b=$!
fence claude claude & c=$!
fence keychain --keychain-only pi & d=$!
wait $a $b $c $d

check "agent gets a temporary token" "$t/default" '^key: [0-9a-f]{64}$'
check "request reaches LiteLLM" "$t/default" '^call: reply'
check "LiteLLM gets the real key" "$t/server.log" '^/v1/models Bearer sk-real-fake$'
check "user arguments are kept" "$t/default" '^args: .*hello$'
check "exit code is kept" "$t/default" '^exit: 7$'
check ".env is readable by default" "$t/default" '^env: A=1 B=2'
check "all sites are open by default" "$t/default" '^example.com: 200'
check "Keychain is closed to pi" "$t/default" '^keychains: .*not permitted'
check "--block-env blocks both files" "$t/strict" '^env: .*\.env: Operation not permitted.*\.js\.env: Operation not permitted'
check "--limit-net blocks other sites" "$t/strict" '^example.com: 000'
check "--limit-net allows GitHub" "$t/strict" '^github.com: 200'
check "claude does not get an exported key" "$t/claude" '^key: $'
check "Keychain is closed to claude" "$t/claude" '^keychains: .*not permitted'
check "--keychain-only passes the real key" "$t/keychain" '^key: sk-real-fake$'
fence bad1 --keychain-only --block-env pi; check "--keychain-only rejects --block-env" "$t/bad1" 'has no sandbox'
fence bad2 setup http://llm.example.com; check "setup rejects plain http" "$t/bad2" 'use an https'
fence bad3 nope; check "unknown agent is rejected" "$t/bad3" 'unknown agent'
[ "$fails" -eq 0 ] && echo "All passed" || { echo "$fails failed"; exit 1; }
