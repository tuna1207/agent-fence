# agent-fence

Run coding agents on macOS without giving them your LiteLLM key.

The key stays in macOS Keychain. [nono](https://github.com/nolabs-ai/nono) runs the agent in the macOS sandbox and gives it a temporary token. A local proxy outside the sandbox swaps that token for the real key.

| Agent | Uses LiteLLM | Notes |
|---|---|---|
| `pi` | Yes | Needs the [LiteLLM extension](https://github.com/Consensys/awesome-pi/blob/main/extensions/litellm-provider.ts) |
| `codex` | Yes | nono replaces the Codex sandbox |
| `claude` | No, keeps its own login | Sandbox only |
| `cursor` | No, keeps its own login | `cursor-agent` only, not the desktop app. Can reach Keychain. |

## Install

```bash
brew install nono
ln -s "$PWD/agent-fence" ~/.local/bin/agent-fence
agent-fence setup https://your-litellm-host
```

`setup` asks for the key. When macOS later asks for access to it, click **Allow**, not **Always Allow**. Deny any request you did not expect.

## Use

```bash
agent-fence pi                              # sandbox, all files in the project, all sites
agent-fence --block-env pi                  # also block .env, .env.* and .js.env
agent-fence --limit-net claude              # also allow only approved sites
agent-fence --site jira.example.com codex   # approve one more site
agent-fence --keychain-only pi              # no sandbox; the agent gets the real key
```

Options go before the agent name. Everything after it goes to the agent.

To make options permanent, use an alias: `alias pif='agent-fence --block-env --limit-net pi'`

## Limits

- By default the agent can read project `.env` files and reach any site. Turn on both options for untrusted work.
- The agent can still spend through LiteLLM while it runs. Use a key with a budget and an expiry date.
- The agent can read and change its own folder (such as `~/.pi`), including logins stored there. A change there also affects later runs outside the sandbox.
- `--keychain-only` hides the key from files and shell history only. The agent can read it.
- Cursor can ask Keychain for your LiteLLM key. macOS shows a prompt first.
- The sandbox shares the macOS kernel. Use a virtual machine for code you do not trust. Keep nono updated.

## Test

```bash
./test.sh
```
