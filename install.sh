#!/bin/bash
# Install or update agent-fence from a clone that no agent works in.
set -euo pipefail

die() { echo "install.sh: $*" >&2; exit 1; }

# In a function, so bash has read it all before the pull replaces this file.
main() {
  local here clone="$HOME/.local/src/agent-fence" bin="$HOME/.local/bin" answer
  here=$(cd "$(dirname "$0")" && pwd -P)
  # This stops mistakes only: an edited copy of this script can skip it.
  [[ "$here" -ef "$clone" ]] || die "run this only from $clone (see README.md)"
  cd "$here"
  [ -z "$(git status --porcelain)" ] || die "$clone has local changes; delete it and clone again"

  git fetch -q origin || die "could not fetch; nothing installed"
  if [ "$(git rev-parse HEAD)" != "$(git rev-parse '@{u}')" ]; then
    git log --oneline 'HEAD..@{u}'
    git diff HEAD '@{u}'
    read -r -p 'Install these changes? [y/N] ' answer || true
    [[ "${answer:-}" == [yY] ]] || die "nothing installed"
    git merge -q --ff-only '@{u}' || die "cannot update; delete $clone and clone again"
    # Local commits were never shown above.
    [ "$(git rev-parse HEAD)" = "$(git rev-parse '@{u}')" ] || die "$clone has its own commits; delete it and clone again"
  fi

  mkdir -p "$bin"
  install -m 755 agent-fence "$bin/agent-fence"
  echo "Installed $bin/agent-fence"

  command -v jq >/dev/null || echo "Missing: jq (brew install jq)"
  command -v nono >/dev/null || echo "Missing: nono (brew install nono). Only --keychain-only works without it."
  [[ ":$PATH:" == *":$bin:"* ]] || echo "Add $bin to your PATH."
  [ -r "${XDG_CONFIG_HOME:-$HOME/.config}/agent-fence/url" ] || echo "Next, run: agent-fence setup"
}

main; exit
