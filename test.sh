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
const s = http.createServer((q, r) => { console.log(q.method, q.url, q.headers.authorization, q.headers["x-api-key"] ?? ""); r.end("reply"); });
s.listen(0, "127.0.0.1", () => console.log("port", s.address().port));
JS
node "$t/server.mjs" > "$t/server.log" & server=$!
for _ in $(seq 50); do grep -q '^port' "$t/server.log" && break; sleep 0.1; done
url="http://127.0.0.1:$(awk '/^port/{print $2}' "$t/server.log")"
echo "$url/v1" > "$t/config/agent-fence/url"

# The real key items open a macOS prompt, so the tests read fake keys instead.
# GitHub addresses point at the fake server.
cat > "$t/bin/nono" <<SH
#!/bin/bash
for a in "\$@"; do case "\$a" in */profile.json) sed -i '' -E -e 's#(keyring://agent-fence/|cmd://)([a-z_]+)#env://TEST_KEY_\2#' -e 's#https://(api\.)?github\.com"#$url"#' "\$a" ;; esac; done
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
cat > "$t/project/bin/claude" <<'SH'
#!/bin/bash
[ "${1:-}" = secrets ] || exec "$(dirname "$0")/pi" "$@"
env | grep -E '^(JIRA_TOKEN|SENTRY_AUTH_TOKEN|MYAPI_API_KEY|GH_TOKEN|GITHUB_TOKEN|NPM_TOKEN)=' | sort
echo "npmrc: $(cat "$NPM_CONFIG_USERCONFIG" 2>&1)"
echo "gitconfig: $(git config --get-regexp '^http\.' | tr '\n' ' ')"
echo "ssh remote: $(git remote get-url origin)"
c() { curl -s -m 8 -o /dev/null --path-as-is "$@"; }
c -u "x:$JIRA_TOKEN" "$JIRA_BASE_URL/jira-get"
c -u "x:$JIRA_TOKEN" -X POST "$JIRA_BASE_URL/jira-post"
c -H "Authorization: Bearer $SENTRY_AUTH_TOKEN" "$SENTRY_BASE_URL/sentry-get"
c -H "X-Api-Key: $MYAPI_API_KEY" -X POST "$MYAPI_BASE_URL/myapi-post"
api() { c -H "Authorization: Bearer $GH_TOKEN" -X "$1" "$GITHUB_API_BASE_URL$2"; }
api GET /repos/acme/app
api GET '/repos/acme/app/pulls?state=open'
api POST /repos/acme/app/pulls
api POST /repos/acme/app/issues/1/comments
api GET /repos/acme/other
api GET /repos/acme/app/../other/up1
api GET /repos/acme/app/%2e%2e/other/up2
api GET /repos/acme/app/..%2fother/up3
api PUT /repos/acme/app/pulls/1/merge
api POST /repos/acme/app/pulls/1/reviews
api DELETE /repos/acme/app
api POST /graphql
gitreq() { c -u "x-access-token:$AGENT_FENCE_GIT_TOKEN" -X "$1" "$GITHUB_GIT_BASE_URL$2"; }
gitreq GET '/acme/app.git/info/refs?service=git-receive-pack'
gitreq POST /acme/app/git-receive-pack
gitreq GET '/acme/other.git/info/refs?service=git-upload-pack'
SH
chmod +x "$t/bin/"* "$t/project/bin/"*
echo A=1 > "$t/project/.env"; echo B=2 > "$t/project/.js.env"
cd "$t/project" || exit 1
git init -q . && git remote add origin git@github.com:acme/app.git
export XDG_CONFIG_HOME="$t/config" PATH="$t/bin:$t/project/bin:$PATH" LITELLM_API_KEY=sk-exported GITHUB_TOKEN=gh-exported
fence() { local out=$1; shift; "$here/agent-fence" "$@" > "$t/$out" 2>&1 < /dev/null; echo "exit: $?" >> "$t/$out"; }

TEST_KEY_litellm=sk-real-fake fence default pi hello & a=$!
TEST_KEY_litellm=sk-real-fake fence strict --block-env --site example.org pi & b=$!
fence claude claude & c=$!
fence keychain --keychain-only pi & d=$!
for args in "jira --host $url" "sentry --host $url" "npm --host $url" "myapi --host $url --header X-Api-Key"; do
  # shellcheck disable=SC2086
  fence add add $args; cat "$t/add" >> "$t/adds"
done
export TEST_KEY_jira=me@x.com:sk-jira TEST_KEY_sentry=sk-sentry TEST_KEY_npm=sk-npm TEST_KEY_myapi=sk-myapi
TEST_KEY_github_api=sk-gh TEST_KEY_github_git=x-access-token:sk-gh \
  fence secrets --with jira --with sentry --with npm --with myapi --with github claude secrets & e=$!
fence without claude secrets & f=$!
wait $a $b $c $d $e $f

check "agent gets a temporary token" "$t/default" '^key: [0-9a-f]{64}$'
check "request reaches LiteLLM" "$t/default" '^call: reply'
check "LiteLLM gets the real key" "$t/server.log" '^GET /v1/models Bearer sk-real-fake '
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

b64() { printf %s "$1" | base64; }
real() { check "$1" "$t/server.log" "^$2"; }
never() { if grep -qE -- "$2" "$t/server.log"; then echo "FAIL  $1"; grep -E -- "$2" "$t/server.log"; fails=$((fails + 1)); else echo "ok    $1"; fi; }
for v in JIRA_TOKEN SENTRY_AUTH_TOKEN MYAPI_API_KEY NPM_TOKEN; do check "agent gets a temporary $v" "$t/secrets" "^$v=[0-9a-f]{64}$"; done
check "agent gets a temporary GH_TOKEN" "$t/secrets" '^GH_TOKEN=ghp_[0-9a-f]{64}$'
check "npmrc holds no key" "$t/secrets" '^npmrc: //127.*_authToken=\$\{NPM_TOKEN\}$'
check "git logs in to this repo only" "$t/secrets" '^gitconfig: http.https://github.com/acme/app.proactiveauth basic http.https://github.com/acme/app.git.proactiveauth basic $'
check "SSH remote goes through https" "$t/secrets" '^ssh remote: https://github.com/acme/app.git$'
real "Jira gets the real login" "GET /jira-get Basic $(b64 "$TEST_KEY_jira")"
never "Jira changes do not carry the login" "^POST /jira-post Basic $(b64 "$TEST_KEY_jira")"
real "Sentry gets the real key" 'GET /sentry-get Bearer sk-sentry'
real "custom header gets the real key" 'POST /myapi-post undefined sk-myapi'
real "GitHub: read this repo" 'GET /repos/acme/app Bearer sk-gh'
real "GitHub: list PRs" 'GET /repos/acme/app/pulls\?state=open Bearer sk-gh'
real "GitHub: open a PR" 'POST /repos/acme/app/pulls Bearer sk-gh'
real "GitHub: comment" 'POST /repos/acme/app/issues/1/comments Bearer sk-gh'
real "git: start a push" 'GET /acme/app.git/info/refs\?service=git-receive-pack Basic '"$(b64 x-access-token:sk-gh)"
real "git: push" 'POST /acme/app/git-receive-pack Basic '"$(b64 x-access-token:sk-gh)"
never "GitHub: no other repo, even with .. in the path" "other.*(sk-gh|$(b64 x-access-token:sk-gh))"
never "GitHub: no merge, review, delete or GraphQL" '(merge|reviews|graphql|DELETE).*sk-gh'
if grep -qE '^(JIRA|SENTRY|MYAPI|NPM|GH_|GITHUB)' "$t/without"; then echo "FAIL  no secrets without --with"; fails=$((fails + 1)); else echo "ok    no secrets without --with, not even an exported GITHUB_TOKEN"; fi
if grep -rq sk- "$t/config"; then echo "FAIL  saved settings hold no key"; fails=$((fails + 1)); else echo "ok    saved settings hold no key"; fi

fence bad1 --keychain-only --block-env pi; check "--keychain-only rejects --block-env" "$t/bad1" 'has no sandbox'
fence bad2 setup http://llm.example.com; check "setup rejects plain http" "$t/bad2" 'use an https'
fence bad3 nope; check "unknown agent is rejected" "$t/bad3" 'unknown agent'
fence bad4 --keychain-only --with jira pi; check "--keychain-only rejects --with" "$t/bad4" 'only with the LiteLLM key'
fence bad5 --with nope pi; check "unknown secret is rejected" "$t/bad5" "run 'agent-fence add nope'"
fence bad6 --with ../url pi; check "secret name cannot be a path" "$t/bad6" 'bad secret name'
fence bad7 add github; check "add github explains itself" "$t/bad7" 'uses your gh login'
fence bad8 add other; check "add needs a host" "$t/bad8" 'needs --host'
fence bad9 add other --host http://api.example.com; check "add rejects plain http" "$t/bad9" 'use an https'
git remote set-url origin https://github.com/acme/web.app; fence remote1 --with github --print-profile claude
check "HTTPS remote is read" "$t/remote1" 'GitHub access to acme/web.app only'
git remote set-url origin https://gitlab.com/acme/app; fence remote2 --with github --print-profile claude
check "other Git hosts are rejected" "$t/remote2" 'not a GitHub repo'
[ "$fails" -eq 0 ] && echo "All passed" || { echo "$fails failed"; exit 1; }
