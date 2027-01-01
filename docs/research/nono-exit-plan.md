# When to leave nono

Decided 2027-01-01. agent-fence uses nono only. We do not support a second engine, and we do not build an abstraction for one.

## Why one engine

- Two engines mean two translations of every security rule, and a gap in either could leak a key.
- A second engine does not protect against a compromised one. Each handles the real keys outside the sandbox.

## Triggers

Start looking for a replacement if any of these happens:

1. A serious macOS security advisory that affects agent-fence stays unfixed for 30 days.
2. A macOS update breaks nono and no fix is coming.
3. nono's license changes so that we can no longer use it freely.

If a nono release is compromised, do not wait: stop using it and revoke the keys it handled.

nono is active today (12 releases from August to December 2026), but one person wrote most of it.

## First candidate: Anthropic sandbox-runtime (`srt`)

A candidate to test, not a promised replacement. From reading the 0.0.84 source, not from running it:

- `allowedDomains` does not accept a bare `*`, so the default "reach any site" mode would have to change.
- We found no built-in way to read keys from Keychain or 1Password.
- Swapping keys over HTTPS needs `tlsTerminate`, which is marked experimental.
- We found no key swapping inside Basic auth, which git and Jira use.
- It is a research preview, and its config may change.

Test first: `pi` under `srt`, from a normal terminal. Our attempt failed with `EPERM`, probably because that session already ran inside nono.

## Until then

- Raise `NONO_MIN` in `agent-fence` when a nono security fix affects us.
- Keep keys limited; see "Limit your keys" in the README.
