#!/usr/bin/env bash
# Is this machine in its declared steady state? -> just steady-check
#
# Runs the existing report-only checks side by side and prints one line per area:
#   OK    matches what dotfiles declares
#   WARN  drifted; the line names what, and the command that fixes it
#   FAIL  broken, not just drifted
#   ????  the check could not tell
#   N/A   does not apply to this machine
# Exit: 0 steady, 1 drift (any WARN/FAIL), 2 no drift found but something could not tell.
#
# Report-only: never installs, links, fetches or writes outside its own temp dir.
# Most of the doctor recipes exit 0 even when they find drift, so this reads their
# output. A check whose output is not recognised is ????, never OK.
#
# Notes in (parentheses) are not drift: uncommitted edits, outdated packages, apps on
# trial that are not installed (docs/app-trials.org), PATH entries macOS or an app
# installer owns.

set -uo pipefail

DOTFILES_DIR="${DOTFILES_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
AI_COUNCIL_DIR="${AI_COUNCIL_DIR:-$HOME/dev/my/ai_council}"
CHECK_TIMEOUT="${STEADY_CHECK_TIMEOUT:-60}"
export DOTFILES_DIR HOMEBREW_NO_AUTO_UPDATE=1
cd "$DOTFILES_DIR" || exit 2

if [ -f "$HOME/.dotfiles.env" ]; then
    # shellcheck disable=SC1091
    source "$HOME/.dotfiles.env"
fi
CLASS="${DOTFILES_MACHINE_CLASS:-}"
if [ -z "$CLASS" ] || [ ! -d "machine-classes/$CLASS" ]; then
    echo "steady-check: no valid machine class (run: just configure)" >&2
    exit 2
fi
BREWFILE="machine-classes/$CLASS/brew/Brewfile"
NPMFILE="machine-classes/$CLASS/npm/packages.txt"

# ── Helpers ──────────────────────────────────────────────────────────────────
have() { command -v "$1" >/dev/null 2>&1; }

# A hung check must not hang the report (macOS has no timeout(1)).
limited() { perl -e 'alarm shift; exec @ARGV or exit 127' "$CHECK_TIMEOUT" "$@"; }

recipe() { limited just --justfile "$DOTFILES_DIR/justfile" "$@" 2>&1; }

# result <status> <detail> [fix]
result() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}"; }

# Lines on stdin -> "a, b, c"
commas() { awk 'NF { out = out (n++ ? ", " : "") $0 } END { print out }'; }

# Text after the marker, for each line of $1 that contains it
marked() { printf '%s\n' "$1" | awk -v m="$2" 'i = index($0, m) { s = substr($0, i + length(m)); sub(/^[^[:alnum:]~.\/$]+/, "", s); print s }'; }

last_line() { printf '%s\n' "$1" | awk 'NF { l = $0 } END { print (l ? l : "no output (failed or timed out)") }'; }

# For checks that print "⚠" per finding, "⏭" to skip and a known all-clear mark
by_marks() { # <output> <rc> <ok-mark> <ok-detail> <fix>
    local found
    found=$(marked "$1" "⚠" | commas)
    if [ -n "$found" ]; then
        result WARN "$found" "$5"
    elif [ "$2" -ne 0 ]; then
        result '????' "$(last_line "$1")"
    elif [[ "$1" == *"⏭"* ]]; then
        result N/A "$(marked "$1" "⏭" | commas)"
    elif [[ "$1" == *"$3"* ]]; then
        result OK "$4"
    else
        result '????' "unrecognised output: $(last_line "$1")"
    fi
}

# ── Areas ────────────────────────────────────────────────────────────────────
area_git() {
    local out rc drift dirty note=""
    out=$(recipe git-status); rc=$?
    if [ "$rc" -ne 0 ]; then result '????' "$(last_line "$out")"; return; fi
    drift=$(printf '%s\n' "$out" | sed -nE 's/^ *(⬇|⬆|→|⚠) +(.*(behind|ahead of|no upstream|differ from pins|Unpushed|Detached HEAD).*)$/\2/p' | commas)
    dirty=$(printf '%s\n' "$out" | grep -cE 'uncommitted change|local change' || true)
    [ "$dirty" -eq 0 ] || note=" (uncommitted edits in $dirty repo(s))"
    if [ -n "$drift" ]; then
        result WARN "$drift" "just git-sync (pull) or just git-push (publish)"
    elif [[ "$out" == *"Everything matches its pin"* ]]; then
        result OK "in sync as of the last fetch$note"
    else
        result '????' "unrecognised output: $(last_line "$out")"
    fi
}

area_stow() {
    local out rc
    out=$(recipe stow-check); rc=$?
    case "$rc" in
        0) result OK "every config is linked" ;;
        1) result WARN "$(printf '%s\n' "$out" | grep -v '^error: ' | commas)" "just stow" ;;
        *) result '????' "$(last_line "$out")" ;;
    esac
}

area_claude() {
    local out rc
    out=$(recipe doctor-check-claude-settings); rc=$?
    by_marks "$out" "$rc" "✓" "folder link, no uncommitted changes" "just doctor-check-claude-settings (says how)"
}

area_onetimesetup() {
    local out rc
    if [ ! -f "$HOME/.onetimesetup.sh" ]; then
        result WARN ".onetimesetup.sh is not stowed" "just stow, then just onetimesetup"
        return
    fi
    # shellcheck disable=SC2016
    out=$(limited bash -c 'source "$HOME/.onetimesetup.sh" && lgreen_onetimesetup_hint' 2>&1); rc=$?
    if [ -n "$out" ]; then
        result WARN "$(printf '%s\n' "$out" | sed -E '/:$/d; s/^(ℹ| )+(- )?//' | commas)" "do what it names, then just onetimesetup"
    elif [ "$rc" -ne 0 ]; then
        result '????' "the onetimesetup hint failed"
    else
        result OK "every step has run, nothing pending"
    fi
}

area_brew_declared() {
    local out rc line name missing="" trials="" outdated note=""
    if ! have brew || [ ! -f "$BREWFILE" ]; then result N/A "no Homebrew or no Brewfile"; return; fi
    out=$(limited brew bundle check --verbose --no-upgrade --file="$BREWFILE" 2>&1); rc=$?
    while IFS= read -r line; do
        name=${line#*→ }                       # "Cask foo needs to be installed."
        name=${name%% needs to be*}
        name=${name#* }
        if grep -F "\"$name\"" "$BREWFILE" | grep -q '# TRIAL'; then
            trials+="$name"$'\n'
        else
            missing+="$name"$'\n'
        fi
    done < <(printf '%s\n' "$out" | grep '→ ' | grep -v '→ Tap ' || true) # taps have their own area
    missing=$(printf '%s' "$missing" | commas)
    trials=$(printf '%s' "$trials" | commas)
    outdated=$(limited brew outdated --quiet 2>/dev/null | wc -l | tr -d ' ')
    [ -z "$trials" ] || note+=" (on trial, not installed: $trials)"
    [ "$outdated" = 0 ] || note+=" ($outdated outdated: just upgrade)"
    if [ -n "$missing" ]; then
        result WARN "not installed: $missing$note" "just install"
    elif [ "$rc" -eq 0 ] || [[ "$out" == *"→ "* ]]; then
        result OK "everything declared is installed$note"
    else
        result '????' "$(last_line "$out")"
    fi
}

area_brew_undeclared() {
    local out rc found
    out=$(recipe doctor-check-undeclared); rc=$?
    # Names sit indented under a "⚠ ... not in the Brewfile:" line, up to a blank line.
    found=$(printf '%s\n' "$out" | awk '/⚠/ { on = 1; next } !NF { on = 0 } on { sub(/^ +/, ""); print }' | commas)
    if [ -n "$found" ]; then
        result WARN "not in the Brewfile: $found" "declare each one, or brew uninstall it"
    elif [ "$rc" -ne 0 ] || [[ "$out" == *"❌"* ]]; then
        result '????' "$(last_line "$out")"
    elif [[ "$out" == *"⏭"* ]]; then
        result N/A "no Homebrew"
    elif [[ "$out" == *"Everything installed is declared"* ]]; then
        result OK "everything installed is declared"
    else
        result '????' "unrecognised output: $(last_line "$out")"
    fi
}

area_taps() {
    local out rc found
    if ! have brew || [ ! -f "$BREWFILE" ]; then result N/A "no Homebrew or no Brewfile"; return; fi
    out=$(recipe doctor-check-taps); rc=$?
    found=$(printf '%s\n' "$out" | awk '
        /Missing taps/   { kind = "missing" }
        /Extra taps/     { kind = "extra" }
        /Untrusted taps/ { kind = "untrusted" }
        kind && /• /     { sub(/^.*• /, ""); print kind " " $0 }' | commas)
    if [ -n "$found" ]; then
        result WARN "$found" "just install (missing, untrusted); brew untap <tap> (extra)"
    elif [ "$rc" -eq 0 ] && [[ "$out" == *"All taps in sync"* ]]; then
        result OK "declared, tapped and trusted"
    else
        result '????' "$(last_line "$out")"
    fi
}

area_npm() {
    local json installed declared missing extra detail=""
    if ! have npm || [ ! -f "$NPMFILE" ]; then result N/A "no npm or no packages.txt"; return; fi
    json=$(limited npm ls -g --depth=0 --json 2>/dev/null)
    if ! installed=$(printf '%s' "$json" | jq -er '.dependencies // {} | keys[]' 2>/dev/null); then
        result '????' "npm ls gave no package list"
        return
    fi
    declared=$(sed -E 's/#.*//; s/[[:space:]]+$//; s/(.)@[^/]*$/\1/' "$NPMFILE" | awk 'NF')
    missing=$(comm -13 <(sort <<< "$installed") <(sort <<< "$declared") | commas)
    # npm ships with node; nobody declares it.
    extra=$(comm -23 <(sort <<< "$installed") <(sort <<< "$declared") | grep -vx npm | commas)
    [ -z "$missing" ] || detail="not installed: $missing"
    [ -z "$extra" ] || detail+="${detail:+; }not in packages.txt: $extra"
    if [ -n "$detail" ]; then
        result WARN "$detail" "just install (missing); npm uninstall -g <name> or declare it (extra)"
    else
        result OK "global packages match packages.txt"
    fi
}

area_file_associations() {
    local out rc
    out=$(recipe doctor-check-file-associations); rc=$?
    if [ "$rc" -eq 0 ] && [ -z "$out" ]; then result N/A "no rules stowed"; return; fi
    by_marks "$out" "$rc" "✅" "all rules in sync" "just apply-file-associations"
}

area_path() {
    local out rc broken found ignored note=""
    out=$(recipe doctor-check-path); rc=$?
    broken=$(marked "$out" "[ERROR]" | commas)
    # Not dotfiles' to fix: path_helper entries, and this repo's own direnv venv.
    found=$(printf '%s\n' "$out" | grep -F '[WARNING]' | grep -vF -e '(from /etc/' -e "$DOTFILES_DIR/.direnv/" || true)
    ignored=$(printf '%s\n' "$out" | grep -cF '(from /etc/' || true)
    [ "$ignored" -eq 0 ] || note=" ($ignored missing dirs owned by macOS or installers)"
    if [ -n "$broken" ]; then
        result FAIL "$broken" "just doctor-check-path (says where)"
    elif [ -n "$found" ]; then
        result WARN "$(marked "$found" "[WARNING]" | commas)" "just doctor-check-path (says where)"
    elif [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then
        result OK "no broken or duplicate entries$note"
    else
        result '????' "$(last_line "$out")"
    fi
}

area_fsmonitor() {
    local out rc
    out=$(recipe doctor-check-fsmonitor); rc=$?
    by_marks "$out" "$rc" "✓" "per repo, daemon count normal" "just doctor-check-fsmonitor (says how)"
}

area_emacs() {
    local out rc
    if ! have emacs; then result N/A "no emacs on PATH"; return; fi
    out=$(recipe doctor-check-emacs-version); rc=$?
    if [ "$rc" -eq 0 ] && [[ "$out" == *"✅"* ]]; then
        result OK "packages match the installed version"
    elif [[ "$out" == *"empty build"* ]]; then
        result WARN "empty package builds: $(printf '%s\n' "$out" | awk '/empty build/ { on = 1; next } /💡/ { on = 0 } on' | sed 's/^ *//' | commas)" \
            "just doctor-check-emacs-version (says how)"
    elif [[ "$out" == *"packages not rebuilt"* ]]; then
        result WARN "Emacs changed version, packages not rebuilt" "just doctor-check-emacs-version (says how)"
    else
        result '????' "$(last_line "$out")"
    fi
}

# The parts of doctor-check-health no other area covers. The whole recipe would also
# report uncommitted edits and outdated packages, which are not drift.
area_health() {
    local out rc errors warnings
    # shellcheck disable=SC2016
    out=$(limited bash -c '
        source "$DOTFILES_DIR/scripts/health/dotfiles-health.sh"
        ERRORS=(); WARNINGS=(); FOUND_BROKEN_SYMLINKS=()
        _check_binaries_execute :
        _check_ssh_config_permissions :
        _find_broken_symlinks true
        for x in ${ERRORS[@]+"${ERRORS[@]}"}; do echo "ERROR $x"; done
        for x in ${WARNINGS[@]+"${WARNINGS[@]}"}; do echo "WARNING $x"; done
        for x in ${FOUND_BROKEN_SYMLINKS[@]+"${FOUND_BROKEN_SYMLINKS[@]}"}; do echo "WARNING broken link $x"; done
        echo done' 2>&1); rc=$?
    errors=$(marked "$out" "ERROR " | commas)
    warnings=$(marked "$out" "WARNING " | commas)
    if [ -n "$errors" ]; then
        result FAIL "$errors${warnings:+, $warnings}" "just doctor-check-health (says how)"
    elif [ -n "$warnings" ]; then
        result WARN "$warnings" "just doctor-check-health (says how)"
    elif [ "$rc" -eq 0 ] && [ "$(last_line "$out")" = "done" ]; then
        result OK "binaries launch, SSH and GnuPG are safe, no broken links"
    else
        result '????' "$(last_line "$out")"
    fi
}

# Names only: a live entry may legitimately hold values the template must not.
area_mcp() {
    local template="$HOME/.claude.json.template" live="$HOME/.claude.json" missing
    if [ ! -f "$template" ]; then result N/A "no template stowed for this class"; return; fi
    if ! missing=$(jq -rn --slurpfile t "$template" --slurpfile l "$live" \
        '($t[0].mcpServers // {} | keys) - ($l[0].mcpServers // {} | keys) | .[]' 2>/dev/null); then
        result '????' "cannot read ~/.claude.json or its template"
    elif [ -n "$missing" ]; then
        result WARN "not in ~/.claude.json: $(commas <<< "$missing")" "just sync-configs (says how)"
    else
        result OK "every template MCP server is present"
    fi
}

area_accounts() {
    local out rc found
    if [ ! -f "$AI_COUNCIL_DIR/justfile" ]; then result N/A "no ai_council checkout"; return; fi
    out=$(limited just --justfile "$AI_COUNCIL_DIR/justfile" --working-directory "$AI_COUNCIL_DIR" accounts --check 2>&1); rc=$?
    found=$(printf '%s\n' "$out" | awk '$1 == "MISSING" { print $3 }' | commas)
    if [ -n "$found" ]; then
        result WARN "missing: $found" "just accounts --check (in ai_council)"
    elif [ "$rc" -eq 0 ] && [[ "$out" == *"missing=0"* ]]; then
        result OK "every login, key and secret is present"
    else
        result '????' "$(last_line "$out")"
    fi
}

# ── Run side by side, print in order ─────────────────────────────────────────
AREAS="git stow claude onetimesetup brew_declared brew_undeclared taps npm
       file_associations path fsmonitor emacs health mcp accounts"

tmp=$(mktemp -d) || exit 2
trap 'rm -rf "$tmp"' EXIT

for area in $AREAS; do
    "area_$area" > "$tmp/$area" 2>/dev/null < /dev/null &
done
wait

echo "🧭 Steady state: $CLASS"
drift=0
unknown=0
for area in $AREAS; do
    status="" detail="" fix=""
    IFS=$'\t' read -r status detail fix < "$tmp/$area"
    [ -n "$status" ] || { status='????'; detail="the check died"; }
    printf '%-4s  %-18s %s\n' "$status" "${area//_/-}" "$detail"
    [ -z "$fix" ] || printf '%-24s fix: %s\n' "" "$fix"
    case "$status" in
        WARN | FAIL) drift=$((drift + 1)) ;;
        '????') unknown=$((unknown + 1)) ;;
    esac
done

echo ""
if [ "$drift" -gt 0 ]; then
    echo "→ $drift area(s) drifted$([ "$unknown" -eq 0 ] || echo ", $unknown could not tell")."
    exit 1
elif [ "$unknown" -gt 0 ]; then
    echo "→ No drift found, but $unknown area(s) could not tell."
    exit 2
fi
echo "✓ Steady."
