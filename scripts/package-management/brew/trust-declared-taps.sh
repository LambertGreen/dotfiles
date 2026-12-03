#!/usr/bin/env bash
# Trust every third-party tap a Brewfile declares.
#
# Homebrew 6+ ignores formulae and casks from untrusted taps, so a fresh
# machine fails `brew bundle install` on every entry from them (seen setting
# up the M5, 2026-12). Declaring a tap in our own Brewfile is the intent to
# trust it, so `just install` runs this before `brew bundle`, and
# `just doctor-fix-taps` runs it on demand. homebrew/* taps need no trust.
#
# Usage: trust-declared-taps.sh <Brewfile>

set -euo pipefail

BREWFILE="${1:?usage: trust-declared-taps.sh <Brewfile>}"

if [ ! -f "$BREWFILE" ]; then
    echo "❌ Brewfile not found: $BREWFILE" >&2
    exit 1
fi

if ! brew trust --help >/dev/null 2>&1; then
    echo "⏭️  brew has no 'trust' command (Homebrew < 6); nothing to do"
    exit 0
fi

taps=()
while IFS= read -r tap; do
    taps+=("$tap")
done < <(sed -n 's/^tap "\([^"]*\)".*/\1/p' "$BREWFILE" | grep -v '^homebrew/' | sort -u)

if [ "${#taps[@]}" -eq 0 ]; then
    echo "✅ No third-party taps declared in $BREWFILE"
    exit 0
fi

echo "🔐 Trusting ${#taps[@]} declared tap(s): ${taps[*]}"
brew trust --tap "${taps[@]}"
