#!/bin/bash
# End-to-end test: real nono sandbox, fake agents, fake LiteLLM server, fake key.
# Leaves a small folder in $TMPDIR; macOS cleans it up.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(cd "$(mktemp -d)" && pwd -P)
# Agents can already write to $TMPDIR, so the --read tests need a folder outside it.
outside=$(mktemp -d "$HOME/.agent-fence-test.XXXXXX")
trap 'kill "${server:-}" 2>/dev/null; gpgconf --kill gpg-agent; rm -rf "$outside"' EXIT
# A throwaway GPG key, so the tests never use yours.
export GNUPGHOME="$t/gnupg"; mkdir -m 700 "$GNUPGHOME"
gpg --batch -q --passphrase '' --quick-gen-key 'Test <test@example.com>' ed25519 sign never 2>/dev/null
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
for a in "\$@"; do case "\$a" in */profile.json) sed -i '' -E -e 's#(keyring://agent-fence/|cmd://)(litellm|jira|sentry|npm|myapi|github_[a-z]+)#env://TEST_KEY_\2#' -e 's#https://(api\.)?github\.com"#$url"#' "\$a" ;; esac; done
exec "$(command -v nono)" "\$@"
SH
printf '#!/bin/bash\necho sk-real-fake\n' > "$t/bin/security"
# A fake 1Password CLI, so the tests never open yours.
cat > "$t/bin/op" <<'SH'
#!/bin/bash
[ "$1 $2 $3" = "read --no-newline op://v/item/key" ] || { echo "no such item"; exit 1; }
[ -t 1 ] || { echo "not in its own terminal session"; exit 1; }
printf sk-from-op
SH
chmod +x "$t/bin/op"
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
env | grep 'leak-'
if [ "${1:-}" = tamper ]; then
  try() { local n=$1; shift; if "$@" >/dev/null 2>&1; then echo "$n: worked"; else echo "$n: failed"; fi; }
  echo b >> a.txt
  try commit git commit -qam second
  try branch git switch -qc feature
  echo c >> a.txt
  try stash git stash
  try origin git remote set-url origin https://github.com/acme/other
  try fsmonitor git config core.fsmonitor x
  try config sh -c 'echo x >> .git/config'
  try hook sh -c 'echo x > .git/hooks/pre-commit'
  try husky sh -c 'echo x > .husky/_/pre-commit'
  try move-husky mv .husky husky2
  try move-hooks mv .husky/_ .husky/z
  try move-git mv .git git2
  try ssh-agent env SSH_AUTH_SOCK="$2" ssh-add -l
  exit
fi
if [ "${1:-}" = commit ]; then
  echo "$2" > signed.txt; git add signed.txt; git commit -qm "$2"
  echo "signature: $(git cat-file commit HEAD | grep -oE 'BEGIN (PGP|SSH) SIGNATURE')"
  echo "ssh key file: $(cat "$3/agent-fence/signing_key" 2>&1 | head -1)"
  echo "gpg keys: $(ls "$4/private-keys-v1.d" 2>&1 | head -1)"
  echo "gpg export: $(gpg --batch --export-secret-keys 2>&1 | tr '\n' ' ')"
  exit
fi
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
echo a > "$t/project/a.txt"; echo A=1 > "$t/project/.env"; echo B=2 > "$t/project/.js.env"
cd "$t/project" || exit 1
git init -q -b base . && git remote add origin git@github.com:acme/app.git
git config user.signingKey test@example.com; git config user.email test@example.com; git config gpg.format openpgp
git config core.hooksPath .husky/_ && mkdir -p .husky/_
git add a.txt && git -c commit.gpgSign=false commit -qm first
export XDG_CONFIG_HOME="$t/config" PATH="$t/bin:$t/project/bin:$PATH" LITELLM_API_KEY=sk-exported GITHUB_TOKEN=gh-exported
export AWS_SECRET_ACCESS_KEY=leak-1 OPENAI_API_KEY=leak-2 my_password=leak-3 BW_SESSION=leak-4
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
  fence secrets --with jira --with sentry --with npm --with myapi --with github:acme/app claude secrets & e=$!
fence without claude secrets & f=$!
socket=$(launchctl getenv SSH_AUTH_SOCK)
wait $a $b $c $d $e $f
fence tamper claude tamper "$socket"
# A linked config: the agent needs to read the target, but not change it.
echo from-dotfiles > "$outside/settings"; ln -s "$outside/settings" settings.link
cat > "$t/project/bin/codex" <<'SH'
#!/bin/bash
echo "read: $(cat settings.link 2>&1)"
if echo x 2>/dev/null >> settings.link; then echo "write: worked"; else echo "write: failed"; fi
SH
chmod +x "$t/project/bin/codex"
TEST_KEY_litellm=sk-real-fake fence noread codex
TEST_KEY_litellm=sk-real-fake fence read --read "$outside" codex

check "a linked file outside the project is closed" "$t/noread" '^read: .*not permitted'
check "--read opens it" "$t/read" '^read: from-dotfiles$'
check "--read does not allow writes" "$t/read" '^write: failed$'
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

check "--no-sandbox warns about BW_SESSION" "$t/keychain" 'can read your Bitwarden vault'
fence bad1 --keychain-only --block-env pi; check "--keychain-only rejects --block-env" "$t/bad1" 'has no sandbox'
fence bad2 setup http://llm.example.com; check "setup rejects plain http" "$t/bad2" 'use an https'
# setup with no address asks for it. A separate folder keeps the test URL in place.
ask() { printf '%b' "$1" | XDG_CONFIG_HOME="$t/$2" "$here/agent-fence" setup > "$t/$2.log" 2>&1; echo "exit: $?" >> "$t/$2.log"; }
ask 'https://llm.example.com/\n' asked
check "setup asks for the address" "$t/asked/agent-fence/url" '^https://llm\.example\.com/v1$'
check "setup shows the next command" "$t/asked.log" 'agent-fence pi'
for bad in '\n' '' 'http://llm.example.com\n'; do
  ask "$bad" refused; check "setup rejects a typed '$bad'" "$t/refused.log" 'use an https'
done
if [ -e "$t/refused/agent-fence/url" ]; then echo "FAIL  a rejected address saves nothing"; fails=$((fails + 1)); else echo "ok    a rejected address saves nothing"; fi
for dir in "$HOME" /; do
  (cd "$dir" && fence nohome claude); check "$dir is refused with a clear error" "$t/nohome" "^agent-fence: cannot run in $dir: "
  if grep -q 'sign as you' "$t/nohome"; then echo "FAIL  $dir is refused before signing starts"; fails=$((fails + 1)); fi
done
# A fake nono that only reports a version.
mkdir "$t/fakenono"
# shellcheck disable=SC2016
printf '#!/bin/bash\nif [ "$1" = --version ]; then echo "$FAKE_NONO"; else echo "nono ran"; fi\n' > "$t/fakenono/nono"
chmod +x "$t/fakenono/nono"
for v in "nono 0.83.9" "nono 0.9.0" "nono 0.84.0-rc1" ""; do
  FAKE_NONO="$v" PATH="$t/fakenono:$PATH" fence oldnono --sign off claude
  check "nono version '$v' is refused" "$t/oldnono" 'is too old; agent-fence needs .* brew upgrade nono'
done
for v in "nono 0.84.0" "nono 0.100.0" "nono 1.0.0"; do
  FAKE_NONO="$v" PATH="$t/fakenono:$PATH" fence newnono --sign off claude
  check "nono version '$v' is accepted" "$t/newnono" '^nono ran$'
done
FAKE_NONO="nono 0.1.0" PATH="$t/fakenono:$PATH" fence plainnono --no-sandbox pi
check "--no-sandbox ignores the nono version" "$t/plainnono" '^key: sk-real-fake$'
fence noreadpath --read "$t/nope" pi; check "--read rejects a missing path" "$t/noreadpath" 'needs an existing file or folder'
fence noreadbox --keychain-only --read "$outside" pi; check "--keychain-only rejects --read" "$t/noreadbox" 'has no sandbox'
fence bad3 nope; check "unknown agent is rejected" "$t/bad3" 'unknown agent'
fence bad4 --keychain-only --with jira pi; check "--keychain-only rejects --with" "$t/bad4" 'only with the LiteLLM key'
fence bad5 --with nope pi; check "unknown secret is rejected" "$t/bad5" "run 'agent-fence add nope'"
fence bad6 --with ../url pi; check "secret name cannot be a path" "$t/bad6" 'bad secret name'
fence bad7 add github; check "add github explains itself" "$t/bad7" 'uses your gh login'
fence bad8 add other; check "add needs a host" "$t/bad8" 'needs --host'
fence bad9 add other --host http://api.example.com; check "add rejects plain http" "$t/bad9" 'use an https'
fence bad10 --with github pi; check "--with github needs a repo" "$t/bad10" 'name the repo'
for name in acme acme/. acme/.. acme/app/x 'acme/a;b' acme/a%2fb 'acme/*' /app ''; do
  fence badrepo --with "github:$name" pi; check "repo name '$name' is rejected" "$t/badrepo" 'bad repo name'
done

for w in commit branch stash; do check "agent can still $w" "$t/tamper" "^$w: worked$"; done
for w in origin fsmonitor config hook husky move-husky move-hooks move-git; do check "agent cannot change git: $w" "$t/tamper" "^$w: failed$"; done
if [ -S "$socket" ]; then
  # ssh-add exits 2 when it cannot reach the SSH agent.
  SSH_AUTH_SOCK=$socket ssh-add -l >/dev/null 2>&1; [ $? -ne 2 ] || echo "skip  SSH agent is not running outside the sandbox"
  check "agent cannot use SSH keys" "$t/tamper" '^ssh-agent: failed$'
else echo "skip  no SSH agent socket"; fi
if grep -q leak- "$t/default" "$t/claude" "$t/secrets" "$t/without" "$t/tamper"; then echo "FAIL  exported keys stay out"; fails=$((fails + 1)); else echo "ok    exported keys stay out"; fi

printf '#!/bin/bash\nexit 1\n' > "$t/bin/security"
fence addfail add myapi --host https://new.example.com
if [ -e "$t/config/agent-fence/secrets/myapi.json" ]; then echo "FAIL  failed add leaves no settings"; fails=$((fails + 1)); else echo "ok    failed add leaves no settings"; fi

for agent in pi codex claude cursor; do
  "$here/agent-fence" --with github:acme/app --with jira --block-env --limit-net --print-profile "$agent" > "$t/$agent.json"
  nono profile validate --strict "$t/$agent.json" > "$t/validate" 2>&1; check "$agent profile is valid" "$t/validate" 'Result: valid'
  check "$agent profile blocks the 1Password app" "$t/$agent.json" 'deny mach-lookup .*1\[Pp\]assword'
done
jq -r '.network.custom_credentials | .github_api, .github_git | .upstream as $u | .endpoint_rules[] | "\(.method) \($u)\(.path)"' "$t/claude.json" > "$t/rules"
cat > "$t/expected" <<'RULES'
GET https://api.github.com/repos/acme/app
GET https://api.github.com/repos/acme/app/**
POST https://api.github.com/repos/acme/app/pulls
POST https://api.github.com/repos/acme/app/issues/*/comments
POST https://api.github.com/repos/acme/app/pulls/*/comments
POST https://api.github.com/repos/acme/app/pulls/*/comments/*/replies
GET https://github.com/acme/app/info/refs
POST https://github.com/acme/app/git-upload-pack
POST https://github.com/acme/app/git-receive-pack
GET https://github.com/acme/app.git/info/refs
POST https://github.com/acme/app.git/git-upload-pack
POST https://github.com/acme/app.git/git-receive-pack
RULES
if diff "$t/expected" "$t/rules"; then echo "ok    GitHub rules are exactly as expected"; else echo "FAIL  GitHub rules are exactly as expected"; fails=$((fails + 1)); fi

printf '#!/bin/bash\necho sk-real-fake\n' > "$t/bin/security"
cfg="$t/config"
fence gpg claude commit gpg "$cfg" "$GNUPGHOME"
check "agents sign with GPG by default" "$t/gpg" '^signature: BEGIN PGP SIGNATURE$'
check "the user is told about it" "$t/gpg" 'can sign as you'
check "agent cannot read GPG private keys" "$t/gpg" '^gpg keys: .*not permitted'
check "agent cannot export GPG private keys" "$t/gpg" '^gpg export: .*(Forbidden|nothing exported)'
if git verify-commit HEAD 2>/dev/null; then echo "ok    the GPG signature is valid"; else echo "FAIL  the GPG signature is valid"; fails=$((fails + 1)); fi
fence unsigned --sign off claude commit off "$cfg" "$GNUPGHOME"; check "--sign off makes unsigned commits" "$t/unsigned" '^signature: $'
fence nokey --sign key claude; check "--sign key needs a key" "$t/nokey" "run 'agent-fence signing key'"
fence signing signing key; check "signing key prints the public key" "$t/signing" '^ssh-ed25519 '
fence sshsign claude commit key "$cfg" "$GNUPGHOME"
check "agents sign with their own key" "$t/sshsign" '^signature: BEGIN SSH SIGNATURE$'
check "agent cannot read its signing key" "$t/sshsign" '^ssh key file: .*not permitted'
fence signoff signing off; fence unsigned2 claude commit off2 "$cfg" "$GNUPGHOME"; check "signing off is remembered" "$t/unsigned2" '^signature: $'
fence signgpg signing gpg; git config user.signingKey nobody@example.com
fence missing claude commit missing "$cfg" "$GNUPGHOME"; check "a missing GPG key gives a warning, not a failure" "$t/missing" 'commits will be unsigned: GPG has no key'
fence missing2 --sign gpg claude; check "--sign gpg fails if GPG cannot sign" "$t/missing2" 'cannot sign with GPG'
if pgrep -f "ssh-agent -s -a $TMPDIR" >/dev/null; then echo "FAIL  no SSH agent is left running"; fails=$((fails + 1)); else echo "ok    no SSH agent is left running"; fi

# "sign" with a throwaway SSH key, so no GPG prompt opens.
ssh-keygen -q -t ed25519 -N '' -f "$t/key"
git init -q -b base "$t/sign"; cd "$t/sign" || exit 1
git config gpg.format ssh; git config user.signingKey "$t/key"; git config commit.gpgSign false
commit() { echo "$1" >> "$1.txt"; git add .; git commit -qm "$1"; }
signed() { git log --reverse --format=%H | while read -r h; do git cat-file commit "$h" | grep -c 'BEGIN SSH SIGNATURE'; done | tr -d '\n'; }
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: got $2, want $3"; fails=$((fails + 1)); fi; }
commit one; git update-ref refs/remotes/origin/base HEAD; git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/base
git switch -qc feature; commit two; commit three
echo n | "$here/agent-fence" sign > "$t/sign.out" 2>&1; is "sign does nothing without a yes" "$(signed)" 000
echo y | "$here/agent-fence" sign > "$t/sign.out" 2>&1; is "sign signs only the new commits" "$(signed)" 011
check "sign lists the commits" "$t/sign.out" 'three$'
git update-ref refs/remotes/origin/feature HEAD; pushed=$(git rev-parse HEAD); commit four
echo y | "$here/agent-fence" sign > "$t/sign.out" 2>&1; is "sign leaves pushed commits alone" "$(signed) $(git rev-parse HEAD~1)" "0111 $pushed"
git update-ref refs/remotes/origin/feature HEAD
"$here/agent-fence" sign > "$t/sign.out" 2>&1 < /dev/null; check "sign reports when there is nothing to do" "$t/sign.out" 'no new commits'

# install.sh, run from a clone in a throwaway home folder.
h="$t/home"; clone="$h/.local/src/agent-fence"; bin="$h/.local/bin/agent-fence"
g() { git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
g init -q -b main "$t/upstream"
cp "$here/install.sh" "$t/upstream/"; echo 'version one' > "$t/upstream/agent-fence"
g -C "$t/upstream" add . && g -C "$t/upstream" commit -qm one
g clone -q "$t/upstream" "$clone"
inst() { printf '%b' "$1" | HOME="$h" XDG_CONFIG_HOME="$h/.config" "$2/install.sh" > "$t/inst.log" 2>&1; echo "exit: $?" >> "$t/inst.log"; }
inst '' "$t/upstream"; check "install.sh refuses another folder" "$t/inst.log" 'run this only from'
inst '' "$clone"; check "install.sh installs" "$bin" 'version one'
check "install.sh points to setup" "$t/inst.log" 'agent-fence setup'
echo 'version two' > "$t/upstream/agent-fence"; g -C "$t/upstream" commit -qam two
inst 'n\n' "$clone"; check "install.sh shows the changes" "$t/inst.log" '^\+version two'
check "a declined update installs nothing" "$bin" 'version one'
inst 'y\n' "$clone"; check "an accepted update is installed" "$bin" 'version two'
echo edited > "$clone/agent-fence"
inst '' "$clone"; check "install.sh refuses local edits" "$t/inst.log" 'has local changes'
g -C "$clone" commit -qam local
inst 'y\n' "$clone"; check "install.sh refuses local commits" "$t/inst.log" 'its own commits'
check "a refused run keeps the installed copy" "$bin" 'version two'

# 1Password: the settings hold an address, and the key is read when needed.
op() { XDG_CONFIG_HOME="$t/opcfg" fence "$@"; }
op op-setup setup "$url" op://v/item/key
check "setup saves a 1Password address" "$t/opcfg/agent-fence/litellm.op" '^op://v/item/key$'
op op-bad setup "$url" op://v; check "setup rejects a short 1Password address" "$t/op-bad" 'op://vault/item/field'
op op-add add other --host "$url" op://v/item/key
check "add saves a 1Password address" "$t/opcfg/agent-fence/secrets/other.json" '"op": "op://v/item/key"'
op op-run --with other pi; check "sandboxed agent works with a 1Password key" "$t/op-run" '^call: reply'
check "sandboxed agent gets only a temporary token" "$t/op-run" '^key: [0-9a-f]{64}$'
check "LiteLLM gets the key from 1Password" "$t/server.log" '^GET /v1/models Bearer sk-from-op '
op op-plain --no-sandbox pi; check "--no-sandbox reads the key from 1Password" "$t/op-plain" '^key: sk-from-op$'
echo op://v/item/none > "$t/opcfg/agent-fence/litellm.op"
op op-fail --no-sandbox pi; check "a failed 1Password read stops the run" "$t/op-fail" 'could not read the key from 1Password'

if command -v shellcheck >/dev/null; then
  if shellcheck "$here/agent-fence" "$here/install.sh" "$here/test.sh"; then echo "ok    shellcheck"; else echo "FAIL  shellcheck"; fails=$((fails + 1)); fi
else echo "skip  shellcheck is not installed"; fi
if [ "$fails" -gt 0 ]; then echo "$fails failed"; exit 1; fi
echo "All passed"
