# agent-fence

A ready-made [nono](https://github.com/nolabs-ai/nono) setup for running coding agents on macOS without giving them your LiteLLM key or other web API keys.

**nono does the security work:** it runs the agent in the macOS sandbox and gives it a temporary token. Its proxy, outside the sandbox, swaps each token for the real key. Keys stay in macOS Keychain, or in [1Password](#1password) if you choose.

**agent-fence does the setup:** it writes the nono profile for each run, with rules for LiteLLM, GitHub, Jira, Sentry, npm and commit signing. It is not a sandbox of its own. If you need other agents, other systems or your own rules, use nono directly.

| Agent | Uses LiteLLM | Notes |
|---|---|---|
| `pi` | Yes | Needs the [LiteLLM extension](https://github.com/Consensys/awesome-pi/blob/main/extensions/litellm-provider.ts) |
| `codex` | Yes | nono replaces the Codex sandbox |
| `claude` | No, keeps its own login | Sandbox only |
| `cursor` | No, keeps its own login | `cursor-agent` only, not the desktop app. Can reach Keychain. |

## Install

You need `git` and `jq`. The sandbox also needs `nono` 0.84.0 or later, and refuses to run with an older one; `--no-sandbox` works without it.

```bash
brew install nono
git clone https://github.com/tuna1207/agent-fence ~/.local/src/agent-fence
~/.local/src/agent-fence/install.sh
agent-fence setup
```

The script copies `agent-fence` to `~/.local/bin`, which must be on your PATH.

To update, run `install.sh` again. It shows what changed and asks before it installs.

**Never run an agent in `~/.local/src/agent-fence` or `~/.local/bin`.** The installed tool runs outside the sandbox, so an agent that can edit it or its source can escape. Always run `install.sh` from that clone, not from a copy you work on.

`setup` asks for your LiteLLM address, then the key. When macOS later asks for access to it, click **Allow**, not **Always Allow**. Deny any request you did not expect.

## Use

```bash
agent-fence pi                              # sandbox, all files in the project, all sites
agent-fence --block-env pi                  # also block .env, .env.* and .js.env
agent-fence --read ~/dotfiles/pi pi         # also read this folder
agent-fence --limit-net claude              # also allow only approved sites
agent-fence --site jira.example.com codex   # approve one more site
agent-fence --no-sandbox pi                 # no sandbox; the agent gets the real key
```

Run it in a project folder, not in `~`, `/`, `/Users` or `~/.local`: nono refuses folders that contain its own files. For quick chats, use an empty folder such as `~/scratch`. `--no-sandbox` has no such limit, but the agent then gets your real key and can reach all your files.

Options go before the agent name. Everything after it goes to the agent.

To make options permanent, use an alias: `alias pif='agent-fence --block-env --limit-net pi'`

**Linked config files:** if files in the agent's folder, such as `~/.pi/agent/settings.json`, are symlinks to another folder, the agent gets `EPERM` until you add that folder with `--read`. It can read but not change the files there, so the agent cannot save settings. It can still replace the links themselves.

## 1Password

To read a key from 1Password, give its `op://` address instead of typing the key. You need the [1Password CLI](https://developer.1password.com/docs/cli/get-started/) with the desktop app integration turned on.

```bash
agent-fence setup https://your-litellm-host op://VAULT/ITEM/FIELD
agent-fence add jira --host yourcompany.atlassian.net op://VAULT/ITEM/FIELD
```

Saving an address removes that key from Keychain. The address is not a secret.

1Password asks you to approve when the key is first used, and again after an hour. Deny any request you did not expect. A wrong address shows up only then, as a failed request.

The tool reads the key in a separate terminal session, so your approval does not carry over to the agent.

**With `--no-sandbox`, the agent can run `op`.** It gets a new prompt that you can deny. If you used `op` in that terminal in the last 10 minutes, it gets no prompt and can read everything, so open a new terminal first.

## Other keys

Save a key once, then turn it on for each run with `--with`. Agents get no saved key unless you ask.

```bash
agent-fence add jira --host yourcompany.atlassian.net      # enter you@example.com:token
agent-fence add sentry                                     # --host for another Sentry address
agent-fence add npm
agent-fence add myapi --host api.example.com               # sent as a Bearer token
agent-fence add other --host api.example.org --header X-Api-Key

agent-fence --with jira --with sentry claude
```

| Name | The agent uses | Limit |
|---|---|---|
| `jira` | `curl -u "x:$JIRA_TOKEN" "$JIRA_BASE_URL/rest/api/3/..."` | GET requests only |
| `sentry` | `SENTRY_AUTH_TOKEN`, `SENTRY_BASE_URL` | GET requests only |
| `npm` | `NPM_TOKEN`; npm needs no setup | Create a read-only token at npm |
| any other | `<NAME>_API_KEY`, `<NAME>_BASE_URL` | None |

Yarn 4 needs this line in `.yarnrc.yml`: `npmAuthToken: "${NPM_TOKEN:-}"`

Remove a key:

```bash
security delete-generic-password -s agent-fence -a jira
rm ~/.config/agent-fence/secrets/jira.json
```

## GitHub

```bash
agent-fence --with github:OWNER/REPO claude
```

This uses your `gh` login, so there is nothing to add. It works only for the repo you name.

- **Allowed:** read the repo, fetch, push, open PRs, and comment.
- **No login for:** other private repos, merging, reviewing, deleting, releases, settings, and GraphQL.

Commands such as `gh pr create` use GraphQL, so they fail. Use the API instead:

```bash
gh api repos/OWNER/REPO/pulls -f title="..." -f head=my-branch -f base=main -f body="..."
```

`--github-full` removes these limits. The agent can then do anything your `gh` login can do.

**Protect your `main` branch on GitHub.** The tool cannot tell branches apart, so an agent can push to any branch that GitHub lets you push to. It can also change CI workflow files.

## Limit your keys

nono handles your real keys, and agents can use every key you turn on. If either is compromised, only the limits on the key itself still hold. Set them where you create the key:

| Key | Set |
|---|---|
| LiteLLM | A key only for agents, with a budget, an expiry date and only the models you need |
| GitHub | `--with github:OWNER/REPO` limits the agent, not your `gh` login, which may reach all your repos. Protect important branches. |
| Jira | An expiry date. The GET-only limit comes from nono; the token itself may be able to write. |
| Sentry | Read-only permissions |
| npm | A read-only token with an expiry date |
| Any other | The smallest permissions and the shortest life the service offers |

If you think a key has leaked, revoke it at the service. Removing it from Keychain is not enough.

## What agents cannot reach

- **Git settings and hooks.** They can run commands outside the sandbox later, so agents can read but not change them. Commit, branch, fetch and push work. `git config`, `git remote add` and branch tracking do not. Use `git push origin HEAD` instead of `git push -u`; with `-u`, the push works but tracking is not saved.
- **Private signing keys.** Agents can ask for signatures, but cannot read a key. See [Signed commits](#signed-commits).
- **SSH keys**, including through the SSH agent.
- **The 1Password app**, including through the `op` command. `--no-sandbox` cannot block this.
- **Your Bitwarden session.** `BW_SESSION` is removed. With `--no-sandbox`, the agent gets it and can read your whole vault, so run `bw lock` first.
- **Exported variables with key-like names**, such as `*TOKEN*`, `*KEY*`, `*SECRET*` and `*PASSWORD*`. A key with an unusual name can still get through. This also removes keys you export for Claude or Cursor, so log in to them instead.

## Signed commits

> **Warning: by default, agents can sign commits as you with your GPG key.**
>
> - A hijacked agent can sign anything as you, and GitHub shows it as **Verified**.
> - While GPG remembers your passphrase, or if it is saved in Keychain, you see no prompt.
> - If your key can also decrypt, the agent may be able to decrypt files it can read.
> - "Verified" no longer means that you reviewed the commit.
>
> Use `--sign off` for untrusted work.

| Setting | Who signs | Notes |
|---|---|---|
| `agent-fence signing gpg` (default) | The agent, with your GPG key | Commits are unsigned, with a message, if GPG is not set up |
| `agent-fence signing key` | The agent, with its own key | Still **Verified** as you, but you can revoke this key alone. It cannot decrypt. |
| `agent-fence signing off` | Nobody | Sign them yourself with `agent-fence sign` |

The setting is saved. To change it for one run, use `--sign gpg`, `--sign key` or `--sign off`.

Agents never see a private key. They reach only GPG's limited socket, which does not export keys, or a private SSH agent that stops with the run.

### Sign after a review

```bash
agent-fence --sign off claude     # tell the agent to commit but not push
agent-fence sign                  # in your own terminal
git push -u origin HEAD
```

`sign` lists the commits that you have not pushed, asks once, and signs them with your normal Git signing key. Commits that are already pushed stay as they are, because signing changes commit IDs.

## For untrusted code

`agent-fence` shares your macOS kernel, so do not use it for code you do not trust. Use [Docker Sandboxes](https://docs.docker.com/sandboxes-cli/) (`sbx`) instead. It runs the agent in a virtual machine.

Set it up once. Use version 0.55.0 or later.

```bash
brew trust --cask docker/tap/sbx
brew install --cask docker/tap/sbx
sbx login
sbx policy init deny-all                               # sites need your approval
sbx settings set ssh.agentForwardingEnabled false      # on by default
sbx daemon restart
```

For each project:

```bash
git clone https://github.com/OWNER/REPO untrusted && cd untrusted
sbx run --clone --skills off --name untrusted claude   # log in with /login

# in another terminal, before you exit the agent
git fetch sandbox-untrusted
git log -p HEAD..sandbox-untrusted/BRANCH              # review before you merge or run anything

sbx rm untrusted                                       # deletes work you did not fetch
```

- **Start from a new clone.** `--clone` stops the agent changing your folder, but it can still read everything there, including `.env`.
- **Blocked sites wait for your approval.** Run `sbx policy approval ls` to see them. The model's own sites already work.
- **Give it model access only.** Do not add GitHub, Jira, npm or signing keys. `sbx secret ls` shows what is saved.

## Not supported

The tool can hide only keys that are sent in web request headers. It does not support:

- SSH keys
- Database passwords
- Seed phrases, and wallet or app-signing keys. Never give these to an agent.
- Encryption keys and client certificates
- Logins that agents store themselves, such as in `~/.pi`
- Keys built into an app, such as an Infura key in a mobile app. Run those builds yourself and use `--block-env` for agents.

## Limits

- **Review changes before you run anything.** Agents can change project files that you run later, such as `package.json` scripts, build files or `.husky/pre-commit`. Those run outside the sandbox.
- By default the agent can read project `.env` files and reach any site. Turn on both options for untrusted work.
- The agent can still use every key you turn on, including spending through LiteLLM. See [Limit your keys](#limit-your-keys).
- The agent can read and change its own folder (such as `~/.pi`), including logins stored there. A change there also affects later runs outside the sandbox.
- `--no-sandbox` (or `--keychain-only`) hides the key from files and shell history only. The agent can read it.
- Cursor can ask Keychain for any saved key. macOS shows a prompt first.
- The sandbox shares the macOS kernel. For code you do not trust, see [For untrusted code](#for-untrusted-code). Keep nono updated.

## Test

```bash
brew install shellcheck   # optional
./test.sh
```
