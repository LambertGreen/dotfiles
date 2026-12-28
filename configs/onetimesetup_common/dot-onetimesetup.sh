#!/usr/bin/env bash
# Onetime setup tasks - Common across all platforms
#
# Usage:
#   source ~/.onetimesetup.sh
#   lgreen_onetimesetup_run_all              # Run all tasks
#   lgreen_onetimesetup_status               # Check completion status
#   LGREEN_ONETIMESETUP_DRYRUN=1 lgreen_onetimesetup_run_all  # Dry-run mode
#
# Test hook for brother instances:
#   lgreen_onetimesetup_test                 # Run all with dry-run

# =============================================================================
# Configuration
# =============================================================================

ONETIMESETUP_MARKER="${HOME}/.dotfiles/onetimesetup.done"
ONETIMESETUP_LOG="${HOME}/.dotfiles/logs/onetimesetup-$(date +%Y%m%d-%H%M%S).log"

# Dry-run mode: set LGREEN_ONETIMESETUP_DRYRUN=1 to test without executing
_onetimesetup_is_dryrun() {
    [ "${LGREEN_ONETIMESETUP_DRYRUN:-0}" = "1" ]
}

# =============================================================================
# Marker & Status Functions
# =============================================================================

lgreen_onetimesetup_check_done() {
    [ -f "$ONETIMESETUP_MARKER" ]
}

lgreen_onetimesetup_mark_done() {
    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "DRYRUN: Would create marker file: $ONETIMESETUP_MARKER"
        return 0
    fi

    mkdir -p "$(dirname "$ONETIMESETUP_MARKER")"
    {
        echo "=== Onetime Setup Completion ==="
        echo "Date: $(date)"
        echo "Hostname: $(hostname 2>/dev/null || echo 'unknown')"
        echo "User: ${USER:-$(whoami)}"
        echo "Platform: $(uname -s)"
        echo ""
        echo "Completed tasks:"
    } > "$ONETIMESETUP_MARKER"
}

lgreen_onetimesetup_record_task() {
    local task_name="$1"
    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "DRYRUN: Would record task: $task_name"
        return 0
    fi
    echo "  - $task_name ($(date))" >> "$ONETIMESETUP_MARKER"
}

# =============================================================================
# New-step detection and pending items (mission work-mac-sync-audit, 2026-12-27)
# =============================================================================
# The marker used to be all-or-nothing: once it existed, run_all did nothing,
# so a step added later never ran on a Mac that was already set up (the work
# Mac missed the Spotlight hotkey, screenshot, Caps Lock and treesit steps).
# Now the marker's mtime is compared with the scripts that define the steps
# (stowed links, so -nt reads the repo file): a newer script means new or
# changed steps, and run_all runs them all again. Every step checks before it
# writes, so a re-run only changes what is not already set.
#
# A step can also leave "pending" lines in the marker: something only the user
# can do (an app that needs its first GUI launch). Pending lines keep the
# reminder alive: run_all re-checks just those, and `just git-sync` says so.

_onetimesetup_scripts() {
    local f
    for f in "$HOME/.onetimesetup.sh" "$HOME/.onetimesetup_osx.sh" \
             "$HOME/.onetimesetup_linux.sh" "$HOME/.onetimesetup_wsl.sh"; do
        if [ -e "$f" ]; then echo "$f"; fi
    done
}

# Prints the step scripts newer than the marker, one per line. Exit 0 if any.
lgreen_onetimesetup_changed_scripts() {
    local f found=1
    [ -f "$ONETIMESETUP_MARKER" ] || return 1
    while IFS= read -r f; do
        if [ "$f" -nt "$ONETIMESETUP_MARKER" ]; then
            echo "$f"
            found=0
        fi
    done < <(_onetimesetup_scripts)
    return $found
}

# Prints the pending items ("<item>: <what to do>"), one per line. Exit 0 if any.
lgreen_onetimesetup_pending() {
    [ -f "$ONETIMESETUP_MARKER" ] || return 1
    grep -q '^  - pending: ' "$ONETIMESETUP_MARKER" || return 1
    sed -n 's/^  - pending: //p' "$ONETIMESETUP_MARKER"
}

lgreen_onetimesetup_record_pending() {
    local item="$1" how="$2"
    _onetimesetup_log "  ⏳ PENDING (yours): $item: $how"
    if _onetimesetup_is_dryrun; then
        return 0
    fi
    echo "  - pending: $item: $how" >> "$ONETIMESETUP_MARKER"
}

_onetimesetup_clear_pending() {
    local tmp
    tmp=$(mktemp) || return 1
    grep -v '^  - pending: ' "$ONETIMESETUP_MARKER" > "$tmp" || true
    mv "$tmp" "$ONETIMESETUP_MARKER"
}

# One short block for other commands (just git-sync) to print. Silent when
# there is nothing to do.
lgreen_onetimesetup_hint() {
    if ! lgreen_onetimesetup_check_done; then
        echo "ℹ onetimesetup has never run here: just onetimesetup"
        return 0
    fi
    local pending
    if lgreen_onetimesetup_changed_scripts >/dev/null; then
        echo "ℹ onetimesetup has new or changed steps since its last run: just onetimesetup"
    fi
    if pending=$(lgreen_onetimesetup_pending); then
        echo "ℹ onetimesetup is waiting on you (just onetimesetup re-checks):"
        printf '%s\n' "$pending" | sed 's/^/    - /'
    fi
}

lgreen_onetimesetup_status() {
    if lgreen_onetimesetup_check_done; then
        echo "✓ Onetime setup completed"
        echo ""
        echo "Details:"
        sed 's/^/  /' "$ONETIMESETUP_MARKER"
        echo ""
        lgreen_onetimesetup_hint
        echo "To force a full re-run: rm $ONETIMESETUP_MARKER && lgreen_onetimesetup_run_all"
        return 0
    else
        echo "⚠ Onetime setup NOT complete"
        echo ""
        echo "Run: lgreen_onetimesetup_run_all"
        echo "Or run individual tasks: lgreen_onetimesetup_<tab>"
        echo ""
        echo "Test mode: LGREEN_ONETIMESETUP_DRYRUN=1 lgreen_onetimesetup_run_all"
        return 1
    fi
}

# =============================================================================
# Logging Functions
# =============================================================================

_onetimesetup_init_log() {
    if _onetimesetup_is_dryrun; then
        return 0
    fi

    mkdir -p "$(dirname "$ONETIMESETUP_LOG")"
    {
        echo "=== Onetime Setup Log ==="
        echo "Date: $(date)"
        echo "Platform: $(uname -s)"
        echo "Dry-run: ${LGREEN_ONETIMESETUP_DRYRUN:-0}"
        echo "========================="
        echo ""
    } > "$ONETIMESETUP_LOG"
}

_onetimesetup_log() {
    local msg="$1"
    echo "$msg"
    if ! _onetimesetup_is_dryrun; then
        echo "$msg" >> "$ONETIMESETUP_LOG"
    fi
}

# =============================================================================
# Cross-Platform Tasks
# =============================================================================

lgreen_onetimesetup_wezterm_completions() {
    _onetimesetup_log "==> Wezterm Shell Completions"

    if ! command -v wezterm >/dev/null 2>&1; then
        _onetimesetup_log "  ⚠ wezterm not installed, skipping"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would create ~/.config/zsh/completions/_wezterm"
        _onetimesetup_log "  DRYRUN: Would create ~/.config/bash/completions/_wezterm"
        lgreen_onetimesetup_record_task "wezterm_completions"
        return 0
    fi

    mkdir -p ~/.config/zsh/completions
    mkdir -p ~/.config/bash/completions

    _onetimesetup_log "  Generating completions..."
    if wezterm shell-completion --shell zsh > ~/.config/zsh/completions/_wezterm && \
       wezterm shell-completion --shell bash > ~/.config/bash/completions/_wezterm; then
        _onetimesetup_log "  ✓ Completions generated"
        lgreen_onetimesetup_record_task "wezterm_completions"
    else
        _onetimesetup_log "  ✗ Failed to generate completions"
    fi
}

lgreen_onetimesetup_gpg_trust() {
    _onetimesetup_log "==> GPG Key Trust Setup"

    if ! command -v gpg >/dev/null 2>&1; then
        _onetimesetup_log "  ⚠ gpg not installed, skipping"
        return 0
    fi

    # Hardcoded personal GPG keys
    local keys="C1D12B816253EFFD 66C09F6FD3D4A735"

    local trusted=0 missing=0 failed=0 fpr
    for key_id in $keys; do
        # --import-ownertrust wants the full 40-hex fingerprint, not a key id.
        fpr=$(gpg --with-colons --fingerprint "$key_id" 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')
        if [ -z "$fpr" ]; then
            _onetimesetup_log "  ⚠ Key $key_id not in this keyring, skipping"
            missing=$((missing + 1))
            continue
        fi

        if gpg --export-ownertrust 2>/dev/null | grep -q "^${fpr}:6:"; then
            _onetimesetup_log "  ✓ $key_id already ultimately trusted"
            trusted=$((trusted + 1))
        elif _onetimesetup_is_dryrun; then
            _onetimesetup_log "  DRYRUN: Would set ultimate trust for key $key_id"
        elif echo "${fpr}:6:" | gpg --import-ownertrust >/dev/null 2>&1; then
            _onetimesetup_log "  ✓ $key_id set to ultimate trust"
            trusted=$((trusted + 1))
        else
            _onetimesetup_log "  ✗ Could not set trust for $key_id"
            failed=$((failed + 1))
        fi
    done

    _onetimesetup_log "  GPG trust: $trusted trusted, $missing not in keyring, $failed failed"
    lgreen_onetimesetup_record_task "gpg_trust"
}

lgreen_onetimesetup_emacs_treesit_grammars() {
    _onetimesetup_log "==> Emacs Tree-sitter Grammars"

    # Grammars are compiled from git sources: needs emacs, git and a C compiler.
    # Without them Emacs would clone + compile synchronously (with a prompt)
    # the first time each language's file is visited.
    local tool
    for tool in emacs git cc; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            _onetimesetup_log "  ⚠ $tool not installed, skipping"
            return 0
        fi
    done
    if [ ! -f "$HOME/.emacs.d/init.el" ]; then
        _onetimesetup_log "  ⚠ ~/.emacs.d/init.el not found (stow emacs first), skipping"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would run lgreen/treesit-install-grammars in batch Emacs"
        lgreen_onetimesetup_record_task "emacs_treesit_grammars"
        return 0
    fi

    _onetimesetup_log "  Installing grammars for treesit-enabled-modes (batch Emacs)..."
    if emacs --batch \
        -l "$HOME/.emacs.d/early-init.el" -l "$HOME/.emacs.d/init.el" \
        --eval '(progn (elpaca-wait) (lgreen/treesit-install-grammars))' \
        >>"$ONETIMESETUP_LOG" 2>&1; then
        _onetimesetup_log "  ✓ Tree-sitter grammars installed"
        lgreen_onetimesetup_record_task "emacs_treesit_grammars"
    else
        _onetimesetup_log "  ✗ Grammar install failed (see $ONETIMESETUP_LOG)"
    fi
}

lgreen_onetimesetup_windsurf_apt_repo() {
    _onetimesetup_log "==> Windsurf APT Repository Setup"

    # Only relevant on Ubuntu where DOTFILES_PLATFORM is set
    if [ "${DOTFILES_PLATFORM:-}" != "ubuntu" ]; then
        _onetimesetup_log "  ⚠ Not Ubuntu (DOTFILES_PLATFORM=${DOTFILES_PLATFORM:-}), skipping"
        return 0
    fi

    local keyring="/usr/share/keyrings/windsurf-stable-archive-keyring.gpg"
    local listfile="/etc/apt/sources.list.d/windsurf.list"
    local repo_url="https://windsurf-stable.codeiumdata.com/wVxQEIWkwPUEAGf3/apt"

    if [ -f "$listfile" ]; then
        _onetimesetup_log "  ✓ Windsurf APT repo already configured ($listfile)"
        lgreen_onetimesetup_record_task "windsurf_apt_repo"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would install Windsurf GPG key to $keyring"
        _onetimesetup_log "  DRYRUN: Would write APT source to $listfile"
        _onetimesetup_log "  DRYRUN: Would run apt-get update"
        lgreen_onetimesetup_record_task "windsurf_apt_repo"
        return 0
    fi

    _onetimesetup_log "  Downloading Windsurf GPG key..."
    if curl -fsSL "https://windsurf-stable.codeiumdata.com/wVxQEIWkwPUEAGf3/windsurf.gpg" \
        | sudo gpg --dearmor -o "$keyring"; then
        _onetimesetup_log "  ✓ GPG key installed to $keyring"
    else
        _onetimesetup_log "  ✗ Failed to install GPG key"
        return 1
    fi

    _onetimesetup_log "  Writing APT source to $listfile..."
    if echo "deb [signed-by=$keyring arch=amd64] $repo_url stable main" \
        | sudo tee "$listfile" >/dev/null; then
        _onetimesetup_log "  ✓ APT source written"
    else
        _onetimesetup_log "  ✗ Failed to write APT source"
        return 1
    fi

    _onetimesetup_log "  Updating apt package list..."
    if sudo apt-get update; then
        _onetimesetup_log "  ✓ apt-get update completed"
    else
        _onetimesetup_log "  ✗ apt-get update failed"
        return 1
    fi

    lgreen_onetimesetup_record_task "windsurf_apt_repo"
    _onetimesetup_log "  ✓ Windsurf APT repository configured"
}

lgreen_onetimesetup_git_remotes() {
    _onetimesetup_log "==> Git Remote URL Configuration"

    if [ ! -f ~/.ssh/config ]; then
        _onetimesetup_log "  ⚠ ~/.ssh/config not found, skipping"
        return 0
    fi

    if ! grep -q "github.com-personal\|github.com-work" ~/.ssh/config; then
        _onetimesetup_log "  ⚠ No GitHub SSH config found in ~/.ssh/config, skipping"
        return 0
    fi

    # Check if we're in a git repo
    if ! git rev-parse --git-dir >/dev/null 2>&1; then
        _onetimesetup_log "  ⚠ Not in a git repository, skipping"
        return 0
    fi

    local current_remote
    current_remote=$(git remote get-url origin 2>/dev/null) || {
        _onetimesetup_log "  ⚠ No origin remote found, skipping"
        return 0
    }

    _onetimesetup_log "  Current remote: $current_remote"

    # Already on a host alias: nothing to ask (run_all re-runs on changed steps).
    case "$current_remote" in
        *@github.com-personal:*|*@github.com-work:*)
            _onetimesetup_log "  ✓ Already uses a GitHub SSH host alias"
            lgreen_onetimesetup_record_task "git_remotes"
            return 0
            ;;
    esac

    _onetimesetup_log ""
    _onetimesetup_log "  Configure GitHub SSH host for this repo?"
    _onetimesetup_log "    1) Personal account (github.com-personal)"
    _onetimesetup_log "    2) Work account (github.com-work)"
    _onetimesetup_log "    3) Skip"

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would prompt for choice and update git remote"
        lgreen_onetimesetup_record_task "git_remotes"
        return 0
    fi

    read -r choice

    # Determine sed command (macOS uses gsed)
    local SED="sed"
    if [ "$(uname -s)" = "Darwin" ]; then
        if command -v gsed >/dev/null 2>&1; then
            SED="gsed"
        else
            _onetimesetup_log "  ⚠ gsed not found (brew install gnu-sed), using sed"
        fi
    fi

    case "$choice" in
        1)
            _onetimesetup_log "  Setting remote to github.com-personal..."
            local new_url
            new_url=$(echo "$current_remote" | $SED "s/git@github\.com\([^:]*\):/git@github.com-personal:/")
            _onetimesetup_log "  New URL: $new_url"
            git remote set-url origin "$new_url"
            _onetimesetup_log "  ✓ Remote updated"
            ;;
        2)
            _onetimesetup_log "  Setting remote to github.com-work..."
            local new_url
            new_url=$(echo "$current_remote" | $SED "s/git@github\.com\([^:]*\):/git@github.com-work:/")
            _onetimesetup_log "  New URL: $new_url"
            git remote set-url origin "$new_url"
            _onetimesetup_log "  ✓ Remote updated"
            ;;
        *)
            _onetimesetup_log "  Skipped"
            ;;
    esac

    lgreen_onetimesetup_record_task "git_remotes"
}

lgreen_onetimesetup_git_remotes_submodules() {
    _onetimesetup_log "==> Git Submodules Remote URL Configuration"

    if ! git rev-parse --git-dir >/dev/null 2>&1; then
        _onetimesetup_log "  ⚠ Not in a git repository, skipping"
        return 0
    fi

    if ! git submodule status >/dev/null 2>&1; then
        _onetimesetup_log "  ⚠ No submodules found, skipping"
        return 0
    fi

    _onetimesetup_log "  Update all submodules to personal account?"
    _onetimesetup_log "    1) Yes"
    _onetimesetup_log "    2) No"

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would update submodule remotes"
        lgreen_onetimesetup_record_task "git_remotes_submodules"
        return 0
    fi

    read -r choice
    if [ "$choice" = "1" ]; then
        _onetimesetup_log "  Updating submodules..."
        # Source this file in submodules context
        git submodule foreach "[ -f ~/.onetimesetup.sh ] && source ~/.onetimesetup.sh && echo '1' | lgreen_onetimesetup_git_remotes"
        _onetimesetup_log "  ✓ Submodules updated"
    else
        _onetimesetup_log "  Skipped"
    fi

    lgreen_onetimesetup_record_task "git_remotes_submodules"
}

# =============================================================================
# Orchestration
# =============================================================================

lgreen_onetimesetup_run_all() {
    if _onetimesetup_is_dryrun; then
        echo "╔════════════════════════════════════════════════════════════╗"
        echo "║  Dotfiles Onetime Setup (DRY-RUN MODE)                    ║"
        echo "╚════════════════════════════════════════════════════════════╝"
    else
        echo "╔════════════════════════════════════════════════════════════╗"
        echo "║  Dotfiles Onetime Setup                                    ║"
        echo "╚════════════════════════════════════════════════════════════╝"
    fi
    echo ""

    if lgreen_onetimesetup_check_done && ! _onetimesetup_is_dryrun; then
        local changed
        changed=$(lgreen_onetimesetup_changed_scripts)
        if [ -z "$changed" ]; then
            if ! lgreen_onetimesetup_pending >/dev/null; then
                echo "✓ Onetime setup is up to date (no step changed since $(date -r "$ONETIMESETUP_MARKER"))"
                echo "  To force a full re-run: rm $ONETIMESETUP_MARKER && just onetimesetup"
                return 0
            fi
            # Only pending items: re-check those, nothing else.
            _onetimesetup_init_log
            _onetimesetup_log "Re-checking pending items (no step changed)..."
            _onetimesetup_clear_pending
            if command -v lgreen_onetimesetup_run_platform_checks >/dev/null 2>&1; then
                lgreen_onetimesetup_run_platform_checks
            fi
            echo ""
            lgreen_onetimesetup_hint
            return 0
        fi
        echo "↻ Steps changed since the last run ($(date -r "$ONETIMESETUP_MARKER")):"
        printf '%s\n' "$changed" | sed 's/^/    /'
        echo "  Re-running every step; each checks before it writes."
        echo ""
    fi

    _onetimesetup_init_log
    _onetimesetup_log "Platform: $(uname -s)"
    _onetimesetup_log ""

    # Initialize marker
    lgreen_onetimesetup_mark_done

    # Run common tasks
    lgreen_onetimesetup_wezterm_completions
    lgreen_onetimesetup_gpg_trust
    lgreen_onetimesetup_emacs_treesit_grammars
    lgreen_onetimesetup_windsurf_apt_repo
    lgreen_onetimesetup_git_remotes

    # Platform-specific tasks run from their respective files
    if command -v lgreen_onetimesetup_run_platform >/dev/null 2>&1; then
        _onetimesetup_log ""
        _onetimesetup_log "Running platform-specific tasks..."
        _onetimesetup_log ""
        lgreen_onetimesetup_run_platform
    fi

    echo ""
    if _onetimesetup_is_dryrun; then
        echo "╔════════════════════════════════════════════════════════════╗"
        echo "║  ✅ Onetime Setup Dry-Run Complete!                        ║"
        echo "╚════════════════════════════════════════════════════════════╝"
        echo ""
        echo "No changes were made. To run for real:"
        echo "  lgreen_onetimesetup_run_all"
    else
        echo "╔════════════════════════════════════════════════════════════╗"
        echo "║  ✅ Onetime Setup Complete!                                ║"
        echo "╚════════════════════════════════════════════════════════════╝"
        echo ""
        echo "Marker: $ONETIMESETUP_MARKER"
        echo "Log: $ONETIMESETUP_LOG"
        lgreen_onetimesetup_hint
    fi
    echo ""
}

# =============================================================================
# Test Hook for Brother Instances
# =============================================================================

lgreen_onetimesetup_test() {
    echo "Running onetime setup in dry-run mode..."
    echo ""
    LGREEN_ONETIMESETUP_DRYRUN=1 lgreen_onetimesetup_run_all
}
