#!/usr/bin/env bash
# Guard: ~/.gnupg must hold keys locally, never inside the dotfiles repo.
#
# Only gpg.conf and gpg-agent.conf are meant to link into dotfiles (gnupg_osx /
# gnupg_* packages). Anything else that resolves into the repo means GnuPG writes
# secrets into a git checkout. Seen 2026-12-01 on greenbook: before
# --no-folding, stow folded ~/.gnupg/private-keys-v1.d into the repo; git
# cannot see an empty directory, so nothing fired until a key landed there.
#
#   exit 0   clean (or no ~/.gnupg yet)
#   exit 1   stray links: stdout names each, "<path> -> <target>", one per line
#
# Called by `just stow` (after linking) and `just doctor-check-health`.
# DOTFILES_DIR overrides the repo for tests; GNUPGHOME / HOME pick the directory.

set -uo pipefail

DOTFILES_DIR="${DOTFILES_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
GNUPG_DIR="${GNUPGHOME:-$HOME/.gnupg}"
ALLOWED=(gpg.conf gpg-agent.conf)

repo=$(cd "$DOTFILES_DIR" 2>/dev/null && pwd -P) || exit 0

# Absolute, symlink-free form of a link's target. Resolves the target's parent
# directory rather than the target itself, so a dangling link still resolves.
resolve_target() {
    local link="$1" t parent
    t=$(readlink "$link") || return 1
    [[ "$t" == /* ]] || t="$(dirname "$link")/$t"
    parent=$(cd "$(dirname "$t")" 2>/dev/null && pwd -P) || { printf '%s\n' "$t"; return 0; }
    printf '%s/%s\n' "$parent" "$(basename "$t")"
}

into_repo() {
    [[ "$1" == "$repo" || "$1" == "$repo/"* ]]
}

stray=0
report() {
    printf '%s -> %s\n' "$1" "$2"
    stray=1
}

# The whole directory folded into the repo: every key GnuPG writes lands there.
if [[ -L "$GNUPG_DIR" ]]; then
    target=$(resolve_target "$GNUPG_DIR")
    if into_repo "$target"; then
        report "$GNUPG_DIR" "$target"
        exit 1
    fi
fi

[[ -d "$GNUPG_DIR" ]] || exit 0

for entry in "$GNUPG_DIR"/* "$GNUPG_DIR"/.[!.]*; do
    [[ -L "$entry" ]] || continue
    name=$(basename "$entry")
    for ok in "${ALLOWED[@]}"; do
        [[ "$name" == "$ok" ]] && continue 2
    done
    target=$(resolve_target "$entry")
    into_repo "$target" && report "$entry" "$target"
done

exit "$stray"
