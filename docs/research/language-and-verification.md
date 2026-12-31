# Should agent-fence change language or be formally verified?

Checked 2026-12-31 against commit `a0fc71a` and nono 0.84.0. "Inference" marks my own judgement.

> The gaps and order of work below are fixed in the PR that adds this file. Line numbers refer to the older commit.

## Recommendation

**Stay in bash. Do not use Lean. Spend the effort on two security gaps and a few checks.**

1. Take the GitHub repo from the command line, for example `--with github:acme/app`. Stop reading it from `origin`. This also removes the URL parsing.
2. Strip exported keys with nono's `environment.deny_vars`.
3. Add tests that check the generated rules exactly, plus `nono profile validate --strict` and shellcheck.

Both gaps are wrong decisions about what to trust. The same design in Go, Rust or Lean would have the same gaps.

## What the script decides, and what can go wrong

nono enforces the sandbox and swaps the keys. The script decides what nono is told to allow.

| Decision | Problem | Another language? | What helps |
|---|---|---|---|
| Which repo gets the login (`agent-fence:212-216`) | **Confirmed gap.** The agent can edit `.git/config`, so it picks the repo for the next run. | No | Do not read the repo from a file the agent can write |
| Which variables reach the agent (`:186`, `:283`) | **Confirmed gap.** Only four names, plus those of `--with` keys, are unset. | No | `deny_vars`, and a test |
| Repo name check (`:214`) | **Confirmed, harmless today.** `acme/..` is accepted. nono then refuses every request I tried. | No, same regex | Reject `.` and `..`; test it |
| Endpoint rules (`:201`, `:225-233`) | A missing or empty list means *allow everything* in nono. No current case found. | Partly: types catch misspelled fields, not missing or broad rules | Exact-match tests |
| Failed `$(...)` used as an argument (`:189`, `:198`, `:223`, `:228`) | bash ignores the failure. Here the empty text makes the next `jq` fail, so the script stops. | Yes, explicit errors | Keep the `jq --argjson` check; test it |
| Saving a key (`:51-53`, `:95-96`) | **Confirmed with a fake `security`.** The new address is saved first. If Keychain then fails, an old key could stay paired with the new address. | No, it is an ordering bug | Save the key first |
| Quoting and lists | No bug found. Arguments are passed as arrays and JSON is built by `jq`. | Yes, this class disappears | shellcheck |

### Gap 1: the agent can choose the next repo

I ran the script twice with a fake token and a local server:

```text
run 1: GitHub access to acme/app only       GET /repos/other/private -> 403
       (the sandboxed agent runs: git remote set-url origin https://github.com/other/private)
run 2: GitHub access to other/private only  GET /repos/other/private -> 200, real token sent
```

The README tells the user to check the printed name (`README.md:70`). That is a weak control for a hard requirement. A `url.*.insteadOf` setting in `.git/config` has the same effect, because `git remote get-url` applies it.

nono had the same kind of bug: it [trusted Git settings that the agent could write](https://github.com/nolabs-ai/nono/security/advisories/GHSA-222m-44fg-jx8g). nono is written in Rust.

### Gap 2: exported keys reach the agent

With fake values exported, `agent-fence --with github claude` passed `AWS_SECRET_ACCESS_KEY`, `OPENAI_API_KEY`, `JIRA_TOKEN`, `NPM_TOKEN` and `GH_ENTERPRISE_TOKEN` to the agent.

This is nono's documented default: the sandbox [inherits all variables](https://github.com/nolabs-ai/nono/blob/v0.84.0/docs/cli/features/environment.mdx) unless the profile filters them. I tested `deny_vars` with `*_TOKEN`, `*_API_KEY`, `*SECRET*` and `*PASSWORD*`. It removed the exported keys I tried and kept nono's temporary tokens. A deny list can miss unusual names. `allow_vars` is stricter but needs more upkeep.

### Also worth knowing

The agent can write Git hooks and `core.fsmonitor` in the project. I confirmed both writes. Those can later run outside the sandbox when the user runs Git. This comes with write access to `.git`, and the README does not mention it.

## Go, Rust or bash

**Bash fits the current size.** The script is 316 lines and mostly builds one JSON file. It needs only `jq`, which this Mac has at `/usr/bin/jq`. `./test.sh` passes in about 5 seconds against the real nono sandbox.

**Go would be my choice if a rewrite became necessary** (inference). It gives explicit errors, typed JSON, built-in [fuzzing](https://go.dev/doc/security/fuzz/) and one binary. It also adds a build step, and it would fix neither gap.

**Rust adds little, even though nono uses it:**

- The [`nono` crate](https://github.com/nolabs-ai/nono/blob/v0.84.0/AGENTS.md) is described as a "policy-free sandbox primitive". Policy lives in `nono-cli`, which has no library target.
- The key-swapping proxy is a separate crate, `nono-proxy`. Using it directly means rebuilding the setup that the CLI already does.
- nono is before 1.0. Its [security policy](https://github.com/nolabs-ai/nono/blob/v0.84.0/SECURITY.md) says breaking changes may occur and guarantees are "not yet stable".

**Signing and Keychain do not favour a rewrite.** In the normal mode nono reads the LiteLLM and `add` keys, not the script. A rewrite that still calls nono changes nothing there. The Homebrew nono binary is ad-hoc signed (`codesign -dv`). A tool that read keys itself would need its own signing and Keychain access plan.

**nono profiles can replace part of the script, not all of it.** Fixed folder lists could move into profile files that use `extends`. I found no profile variable for "the current GitHub repo". nono's `command_policies` can also limit `gh` subcommands. Moving the folder lists would save few lines, so I would not do it now. A repo-scoped GitHub credential would be a reasonable upstream request.

**A narrower GitHub token is a useful second layer.** A fine-grained token can be [limited to chosen repos, permissions and an expiry date](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens). GitHub then enforces the repo limit itself. It cannot replace the endpoint rules: [merging a PR needs only Contents write](https://docs.github.com/en/rest/authentication/permissions-required-for-fine-grained-personal-access-tokens), which pushing also needs.

## Lean

**What could be proved.** Model a request as a method and a path. Then prove: "for every valid repo R, each request the rules allow is one of the listed actions on R." That is a small, real theorem.

**What would stay trusted:**

- The bash and `jq` code matching the model
- nono's path matching, proxy and Keychain access
- Seatbelt and the macOS kernel
- How GitHub reads URLs, redirects and permissions
- The choice of R, which is where gap 1 is

The most relevant real failure was in the trusted part. nono's matcher and a server could read `..;x` differently, which [bypassed endpoint rules](https://github.com/nolabs-ai/nono/security/advisories/GHSA-8r33-hr9m-69wh). A proof about agent-fence would have assumed that away.

**How AWS Cedar does it.** Cedar is the closest precedent I found, and it does not prove its production code. From the [authors' paper](https://arxiv.org/pdf/2407.01688):

- They prove properties of a Lean model. They then send millions of random inputs to the model and the Rust code and compare the answers.
- The 2024 sizes were 1,673 lines of model, 5,714 of proofs and 15,693 of production Rust.
- Proof work found 4 bugs. Differential and property testing found 21.
- The parser was not modelled in Lean.

The [public repo](https://github.com/cedar-policy/cedar-spec) still has this structure. Cedar is a policy language with many users and unlimited possible policies. agent-fence has one fixed set of 12 GitHub rules. The cost does not match (inference).

**Cheaper options:**

| Option | Verdict |
|---|---|
| Exact comparison of the generated rules | **Do it.** The rules are fixed apart from the repo name. |
| Table of bad repo names and paths | **Do it.** Include `.`, `..`, encoded slashes, `;`, case changes and extra segments. |
| `nono profile validate --strict` | **Do it, but know its limits.** It caught a misspelled field and an unknown credential. It accepted missing rules, empty rules, `/**` and `..`. |
| shellcheck | **Do it.** Version 0.11.0 stops at `agent-fence:250` because of `[ "$kind" "$p" ]`. With that line replaced in a copy, it reported only two minor notes. |
| `nono why` | Useful for file and site checks. Its help shows no option for a proxy route's method and path. |
| Random or property tests | Later, if the rules become configurable. |
| SMT or Alloy | No. There is no complex rule interaction to search. |

## Order of work

1. Require `--with github:OWNER/REPO`, and reject `.` and `..`.
2. Add `deny_vars`, with a test that exports fake keys.
3. Add exact-rule tests, a two-run tampering test, profile validation and shellcheck.
4. Save the key before the address.
5. Add the Git hooks risk to the README.

## What would change this advice

- **Go:** other people install it, it must support Linux or Windows, it handles keys itself in normal use, or it gains complex state or parsing.
- **Rust:** nono publishes a stable library for profiles and credential routes, or the feature moves into nono.
- **Property tests or SMT:** users can write their own rules, or rules can overlap and conflict.
- **Lean:** it becomes a shared policy engine that many people depend on, with a written specification and someone to maintain the proofs.
- **A virtual machine instead:** the agent or its code is assumed hostile. No wrapper language fixes a shared kernel.

## Not verified

- No real GitHub login, Keychain item or agent was used. The tests used fake keys and a local server.
- I did not confirm that a real Keychain failure can leave an old key in place.
- The advisory for the endpoint bypass lists no fixed version for 0.73.0 and later. The 0.84.0 source does [reject ambiguous paths](https://github.com/nolabs-ai/nono/blob/v0.84.0/crates/nono-proxy/src/config.rs#L1905-L1960). I did not confirm that the fix is complete.
- I did not audit nono or Seatbelt.
- I did not build a Go or Rust version, so the comparison of effort is inference.

## Other sources

- Local code: `agent-fence`, `test.sh`, `README.md`
- nono source: [tag v0.84.0](https://github.com/nolabs-ai/nono/tree/v0.84.0), commit `be43c7e`
- [nono command policies and Git path tokens](https://github.com/nolabs-ai/nono/blob/v0.84.0/docs/cli/features/tool-sandbox.mdx)
- [Cedar test targets](https://github.com/cedar-policy/cedar-spec/blob/main/cedar-drt/README.md)
