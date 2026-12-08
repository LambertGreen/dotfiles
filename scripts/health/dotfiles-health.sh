#!/usr/bin/env bash

# Dotfiles Health Check Tool
# A comprehensive tool for validating and maintaining dotfiles symlink health
#
# Usage:
#   source dotfiles-health.sh
#   dotfiles_health_check [--verbose] [--log <file>]
#   dotfiles_cleanup_broken_links [--remove]

set -euo pipefail

# =============================================================================
# CONFIGURATION
# =============================================================================

# Use environment variables if set (for testing), otherwise use defaults
if [[ -z "${DOTFILES_DIR:-}" ]]; then
    # Find dotfiles directory based on script location
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
    DOTFILES_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
fi

# Use TEST_HOME if set (for testing), otherwise use actual HOME
TEST_HOME="${TEST_HOME:-$HOME}"

# Fix Windows path case sensitivity issue with MSYS2
# MSYS2 uses lowercase /c/users but filesystem uses /c/Users
if [[ "$TEST_HOME" == "/c/users/"* ]]; then
    TEST_HOME="/c/Users${TEST_HOME#/c/users}"
fi

OLD_SYSTEM_PACKAGES=(emacs hammerspoon nvim alfred-settings autohotkey)

# =============================================================================
# SHARED SYMLINK DETECTION
# =============================================================================

# Check if a single symlink is broken
# Usage: _is_symlink_broken "/path/to/symlink"
# Returns: 0 if broken, 1 if valid
_is_symlink_broken() {
    local link="$1"
    local target link_dir
    target=$(readlink "$link" 2>/dev/null || true)

    # Test target existence from the symlink's directory context (handles relative paths)
    link_dir=$(dirname "$link")
    if [[ -z "$target" ]] || ! (cd "$link_dir" && test -e "$target"); then
        return 0  # Broken
    else
        return 1  # Valid
    fi
}

# Find broken symlinks that point to dotfiles directory
# Usage: _find_broken_symlinks
# Sets: FOUND_BROKEN_SYMLINKS array with broken symlink paths
# Get standard dotfile search directories
# Returns: array of directories to search for symlinks
_get_search_directories() {
    local dirs=()
    dirs+=("$TEST_HOME")  # Home directory (depth 1 only)
    [[ -d "$TEST_HOME/.config" ]] && dirs+=("$TEST_HOME/.config")
    [[ -d "$TEST_HOME/.local/share/applications" ]] && dirs+=("$TEST_HOME/.local/share/applications")

    # Common dotfile directories
    local dotfile_dirs=("$TEST_HOME/.hammerspoon" "$TEST_HOME/.tmux" "$TEST_HOME/.gnupg" "$TEST_HOME/.spacemacs.d" "$TEST_HOME/.doom.d")
    if [[ "$OSTYPE" == "darwin"* ]]; then
        dotfile_dirs+=("$TEST_HOME/Library/Application Support/Code/User" "$TEST_HOME/Library/Application Support/Cursor/User" "$TEST_HOME/Library/Keybindings")
    elif [[ -d "$TEST_HOME/AppData" ]]; then
        dotfile_dirs+=("$TEST_HOME/AppData/Local" "$TEST_HOME/AppData/Roaming")
    fi

    for dir in "${dotfile_dirs[@]}"; do
        [[ -d "$dir" ]] && dirs+=("$dir")
    done

    printf '%s\n' "${dirs[@]}"
}

# Core function to find broken symlinks in dotfile locations
# Args: filter_dotfiles_only (true/false) - if true, only include symlinks pointing to dotfiles repo
# Sets FOUND_BROKEN_SYMLINKS array with results
_find_broken_symlinks() {
    local filter_dotfiles_only="${1:-false}"
    FOUND_BROKEN_SYMLINKS=()

    # Get search directories using shared function
    local search_dirs=()
    while IFS= read -r dir; do
        search_dirs+=("$dir")
    done < <(_get_search_directories)

    # Find broken symlinks using find (fd doesn't handle broken symlinks well)
    for dir in "${search_dirs[@]}"; do
        local depth_args=""
        [[ "$dir" == "$TEST_HOME" ]] && depth_args="-maxdepth 1"

        # Exclude Temp directory on Windows
        local exclude_args=""
        if [[ "$dir" == *"AppData/Local"* ]]; then
            exclude_args="-path '*/Temp/*' -prune -o"
        fi

        while IFS= read -r link; do
            if [[ "$filter_dotfiles_only" == "true" ]]; then
                _check_dotfile_symlink "$link" && FOUND_BROKEN_SYMLINKS+=("$link")
            else
                FOUND_BROKEN_SYMLINKS+=("$link")
            fi
        done < <(eval "find \"$dir\" $depth_args $exclude_args -type l -exec test ! -e {} \; -print" 2>/dev/null)
    done
}

# Helper function to check if broken symlink points to dotfiles directory
_check_dotfile_symlink() {
    local link="$1"
    local target link_dir
    target=$(readlink "$link" 2>/dev/null || true)

    # Check if target contains the actual dotfiles directory path
    if [[ "$target" == *"$DOTFILES_DIR"* ]]; then
        return 0
    fi

    # For relative paths, resolve from the link's directory
    link_dir=$(dirname "$link")
    local resolved_target=""
    if [[ -n "$target" ]]; then
        if [[ "$OSTYPE" == "darwin"* ]]; then
            # macOS realpath doesn't support -m flag
            resolved_target=$(cd "$link_dir" 2>/dev/null && realpath "$target" 2>/dev/null || echo "")
        else
            # Linux realpath supports -m for missing paths
            resolved_target=$(cd "$link_dir" 2>/dev/null && realpath -m "$target" 2>/dev/null || echo "")
        fi
    fi

    if [[ -n "$resolved_target" ]] && [[ "$resolved_target" == *"$DOTFILES_DIR"* ]]; then
        return 0
    fi

    # Also check for common dotfiles directory patterns
    [[ "$target" == *"/dotfiles/"* ]] || [[ "$target" == *"/.dotfiles/"* ]] || [[ "$target" == *"dotfiles/"* ]]
}

# Categorize symlinks by type (new system, legacy, broken)
# Sets: NEW_LINKS, OLD_LINKS, BROKEN_LINKS (WARNINGS/ERRORS are owned by dotfiles_check_health)

# Categorize symlinks by type (new system, legacy, broken)
# Sets: NEW_LINKS, OLD_LINKS, BROKEN_LINKS (WARNINGS/ERRORS are owned by dotfiles_check_health)
_categorize_symlinks() {
    # Initialize arrays
    #
    # NOTE: deliberately does NOT reset WARNINGS/ERRORS. This runs after the
    # _check_* functions, so resetting them here discarded every finding they
    # had accumulated — the summary then computed HEALTHY from an empty array
    # while the report above it listed the problems. Those two arrays are
    # owned by dotfiles_check_health and initialized there, once, up front.
    NEW_LINKS=()
    OLD_LINKS=()
    BROKEN_LINKS=()

    # First, find broken symlinks pointing to dotfiles directory (filtered)
    _find_broken_symlinks true
    # Safely copy array, handling empty case
    if [[ ${#FOUND_BROKEN_SYMLINKS[@]} -gt 0 ]]; then
        BROKEN_LINKS=("${FOUND_BROKEN_SYMLINKS[@]}")
        for link in "${BROKEN_LINKS[@]}"; do
            ERRORS+=("Broken symlink: $link")
        done
    else
        BROKEN_LINKS=()
    fi

    # Now categorize non-broken symlinks that point to dotfiles
    # Use same search locations as _find_broken_symlinks for consistency
    local search_dirs=()
    while IFS= read -r dir; do
        search_dirs+=("$dir")
    done < <(_get_search_directories)

    # Find all non-broken symlinks that point to dotfiles
    if command -v fd >/dev/null 2>&1; then
        for dir in "${search_dirs[@]}"; do
            local depth_args=()
            [[ "$dir" == "$TEST_HOME" ]] && depth_args=(--max-depth 1)

            while IFS= read -r link; do
                # Skip if broken (already handled)
                local is_broken=false
                if [[ ${#BROKEN_LINKS[@]} -gt 0 ]]; then
                    for broken in "${BROKEN_LINKS[@]}"; do
                        [[ "$link" == "$broken" ]] && is_broken=true && break
                    done
                fi
                [[ "$is_broken" == "true" ]] && continue

                # Only process symlinks that point to dotfiles
                if [[ -L "$link" ]] && [[ -e "$link" ]] && _check_dotfile_symlink "$link"; then
                    local target
                    if ! target=$(readlink "$link" 2>/dev/null); then
                        continue
                    fi
                    local display_link="$link"

                    # Make display path relative to home if possible
                    [[ "$link" == "$TEST_HOME/"* ]] && display_link="${link#"$TEST_HOME"/}"

                    if [[ "$target" == *"/configs/"* ]]; then
                        # New system link
                        NEW_LINKS+=("$display_link -> $target")
                    else
                        # Check if it's an old system package
                        local is_old=false
                        for pkg in "${OLD_SYSTEM_PACKAGES[@]}"; do
                            if [[ "$target" == *"/$pkg"* ]]; then
                                OLD_LINKS+=("$display_link -> $target")
                                WARNINGS+=("Legacy symlink detected: $display_link -> $target")
                                is_old=true
                                break
                            fi
                        done
                        if [[ "$is_old" == "false" ]]; then
                            NEW_LINKS+=("$display_link -> $target")
                        fi
                    fi
                fi
            # ${a[@]+"${a[@]}"} (not "${a[@]}"): macOS ships bash 3.2, where
            # expanding an empty array under `set -u` is an "unbound variable"
            # error. That killed this subshell for every dir without a depth
            # limit, silently skipping those dirs in the symlink audit.
            done < <(fd --hidden --type symlink ${depth_args[@]+"${depth_args[@]}"} . "$dir" 2>/dev/null)
        done
    else
        # Fallback to find (same logic as fd version)
        for dir in "${search_dirs[@]}"; do
            local find_depth_args=""
            [[ "$dir" == "$TEST_HOME" ]] && find_depth_args="-maxdepth 1"

            # Exclude Temp directory on Windows
            local find_exclude_args=""
            if [[ "$dir" == *"AppData/Local"* ]]; then
                find_exclude_args="-path '*/Temp/*' -prune -o"
            fi

            while IFS= read -r link; do
                # Skip if broken (already handled)
                local is_broken=false
                if [[ ${#BROKEN_LINKS[@]} -gt 0 ]]; then
                    for broken in "${BROKEN_LINKS[@]}"; do
                        [[ "$link" == "$broken" ]] && is_broken=true && break
                    done
                fi
                [[ "$is_broken" == "true" ]] && continue

                # Only process symlinks that point to dotfiles
                if [[ -L "$link" ]] && [[ -e "$link" ]] && _check_dotfile_symlink "$link"; then
                    local target
                    if ! target=$(readlink "$link" 2>/dev/null); then
                        continue
                    fi
                    local display_link="$link"

                    # Make display path relative to home if possible
                    [[ "$link" == "$TEST_HOME/"* ]] && display_link="${link#"$TEST_HOME"/}"

                    if [[ "$target" == *"/configs/"* ]]; then
                        # New system link
                        NEW_LINKS+=("$display_link -> $target")
                    else
                        # Check if it's an old system package
                        local is_old=false
                        for pkg in "${OLD_SYSTEM_PACKAGES[@]}"; do
                            if [[ "$target" == *"/$pkg"* ]]; then
                                OLD_LINKS+=("$display_link -> $target")
                                WARNINGS+=("Legacy symlink detected: $display_link -> $target")
                                is_old=true
                                break
                            fi
                        done
                        if [[ "$is_old" == "false" ]]; then
                            NEW_LINKS+=("$display_link -> $target")
                        fi
                    fi
                fi
            done < <(eval "find \"$dir\" $find_depth_args $find_exclude_args -type l -print" 2>/dev/null)
        done
    fi
}


# =============================================================================
# PACKAGE HEALTH CHECKS
# =============================================================================

# Check if package manager is available
check_package_manager() {
    local pm="$1"

    case "${pm}" in
        brew)
            command -v brew >/dev/null 2>&1
            ;;
        brew-cask)
            # brew-cask is Homebrew, not a separate binary. Falling through to
            # the catch-all below reported "not available on this system" on
            # every macOS run, contradicting `just update`, which detects and
            # checks it.
            command -v brew >/dev/null 2>&1
            ;;
        mas)
            command -v mas >/dev/null 2>&1
            ;;
        apt)
            command -v apt >/dev/null 2>&1
            ;;
        pacman)
            command -v pacman >/dev/null 2>&1
            ;;
        pip)
            command -v pip3 >/dev/null 2>&1 || command -v pip >/dev/null 2>&1
            ;;
        npm)
            command -v npm >/dev/null 2>&1
            ;;
        gem)
            command -v gem >/dev/null 2>&1
            ;;
        cargo)
            command -v cargo >/dev/null 2>&1
            ;;
        scoop)
            command -v scoop >/dev/null 2>&1
            ;;
        choco)
            command -v choco >/dev/null 2>&1
            ;;
        winget)
            command -v winget >/dev/null 2>&1
            ;;
        snap)
            command -v snap >/dev/null 2>&1
            ;;
        *)
            return 1
            ;;
    esac
}

# Check package health using native package manager files
# Usage: _check_package_health log_output
_check_package_health() {
    local log_output="$1"

    $log_output "🔧 Package Health Checks"

    # Load machine class configuration
    local machine_class_env="${HOME}/.dotfiles.env"
    if [[ ! -f "$machine_class_env" ]]; then
        $log_output "  • ⚠️  Machine class not configured. Run: just configure"
        WARNINGS+=("Machine class not configured")
        $log_output
        return
    fi

    # shellcheck disable=SC1090
    source "$machine_class_env"
    if [[ -z "${DOTFILES_MACHINE_CLASS:-}" ]]; then
        $log_output "  • ⚠️  DOTFILES_MACHINE_CLASS not set"
        WARNINGS+=("DOTFILES_MACHINE_CLASS not set")
        $log_output
        return
    fi

    local machine_dir="$DOTFILES_DIR/machine-classes/$DOTFILES_MACHINE_CLASS"
    if [[ ! -d "$machine_dir" ]]; then
        $log_output "  • ⚠️  Machine class directory not found: $machine_dir"
        WARNINGS+=("Machine class directory not found")
        $log_output
        return
    fi

    $log_output "  • Machine class: $DOTFILES_MACHINE_CLASS"

    # Arrays to track passed and failed packages for verbose output
    PACKAGE_PASSED=()
    PACKAGE_FAILED=()

    local checked_packages=0
    local failed_packages=0

    # Detect system PM and warn if not configured
    local system_pm=""
    if command -v apt >/dev/null 2>&1; then
        system_pm="apt"
    elif command -v pacman >/dev/null 2>&1; then
        system_pm="pacman"
    fi

    if [[ -n "$system_pm" ]] && [[ ! -d "$machine_dir/$system_pm" ]]; then
        $log_output "  • ⚠️  System PM '$system_pm' available but not configured"
        $log_output "    💡 Tip: Export installed packages and add $system_pm/packages.txt to machine class"
        $log_output "    💡 Run: $system_pm list --installed (or similar) to see what's installed"
        WARNINGS+=("System PM $system_pm not configured - consider exporting installed packages")
    fi

    # Check each package manager that has configuration
    for pm_dir in "$machine_dir"/*; do
        if [[ ! -d "$pm_dir" ]]; then
            continue
        fi

        local pm_name
        pm_name=$(basename "$pm_dir")

        # Skip stow directory - it's for configuration, not package management
        if [[ "$pm_name" == "stow" ]]; then
            continue
        fi

        $log_output "  • Checking $pm_name packages..."

        # Check if package manager is available
        if ! check_package_manager "$pm_name"; then
            $log_output "    - ⚠️  $pm_name not available on this system"
            WARNINGS+=("$pm_name package manager not available")
            continue
        fi

        # Check packages based on package manager type
        case "$pm_name" in
            brew)
                # Check for single Brewfile first (current standard)
                if [[ -f "$pm_dir/Brewfile" ]]; then
                    $log_output "    - ✅ Using standard Brewfile"

                    # Count packages in Brewfile
                    local brew_count cask_count
                    brew_count=$(grep -c '^brew ' "$pm_dir/Brewfile" 2>/dev/null || echo 0)
                    cask_count=$(grep -c '^cask ' "$pm_dir/Brewfile" 2>/dev/null || echo 0)
                    # Strip any newlines or carriage returns from grep output
                    brew_count="${brew_count//[$'\r\n']/}"
                    cask_count="${cask_count//[$'\r\n']/}"
                    local total_brewfile=$((${brew_count:-0} + ${cask_count:-0}))

                    # Get system info
                    local brew_info installed_formulae installed_casks
                    # sed -n '1p' (not head -n 1): head closes the pipe after the
                    # first line, and brew 6.x prints three — the resulting SIGPIPE
                    # is fatal under `set -euo pipefail`. sed drains the stream.
                    brew_info=$(brew --version 2>/dev/null | sed -n '1p')
                    installed_formulae=$(brew list --formula 2>/dev/null | wc -l | tr -d ' ')
                    installed_casks=$(brew list --cask 2>/dev/null | wc -l | tr -d ' ')

                    $log_output "    - 📊 $brew_info"
                    $log_output "    - 📦 Brewfile: $brew_count formulae, $cask_count casks ($total_brewfile total)"
                    $log_output "    - 🏠 Installed: $installed_formulae formulae, $installed_casks casks"

                    # Check if packages match Brewfile. --verbose names each
                    # unsatisfied entry ("→ Formula docker needs to be unlinked.");
                    # without it the warning said nothing actionable (2026-10-05).
                    # No auto-update: a health check should not move brew's index.
                    local bundle_out=""
                    if bundle_out=$(HOMEBREW_NO_AUTO_UPDATE=1 brew bundle check --verbose --file="$pm_dir/Brewfile" 2>&1); then
                        $log_output "    - ✅ All Brewfile packages installed"
                        PACKAGE_PASSED+=("$pm_name (Brewfile)")
                    else
                        $log_output "    - ⚠️  Some Brewfile packages missing or outdated:"
                        local bundle_line
                        while IFS= read -r bundle_line; do
                            case "$bundle_line" in
                                "→ "*) $log_output "        $bundle_line" ;;
                            esac
                        done <<< "$bundle_out"
                        WARNINGS+=("$pm_name: Some packages missing or outdated")
                        PACKAGE_FAILED+=("$pm_name (Brewfile)")
                        failed_packages=$((failed_packages + 1))
                    fi
                    checked_packages=$((checked_packages + 1))

                # Experimental split format (used in some Docker tests)
                elif [[ -f "$pm_dir/packages.user" ]] || [[ -f "$pm_dir/packages.admin" ]]; then
                    $log_output "    - ℹ️  Using experimental split packages format (Docker testing)"
                    PACKAGE_PASSED+=("$pm_name (split format)")
                    checked_packages=$((checked_packages + 1))

                # Brewfile.* split format (used on personal mac for sudo separation)
                elif [[ -f "$pm_dir/Brewfile.formulas.non_admin" ]]; then
                    $log_output "    - ℹ️  Using Brewfile.* split format (personal mac)"

                    # Count packages across all classified Brewfiles
                    local total_formulae=0 total_casks=0 total_mas=0
                    local brewfile_count=0

                    for brewfile in "$pm_dir"/Brewfile.*; do
                        if [[ -f "$brewfile" ]]; then
                            local filename count
                            filename=$(basename "$brewfile")
                            if [[ "$filename" == *"formulas"* ]]; then
                                count=$(grep -c '^brew ' "$brewfile" 2>/dev/null || echo 0)
                                total_formulae=$((total_formulae + count))
                            elif [[ "$filename" == *"casks"* ]]; then
                                count=$(grep -c '^cask ' "$brewfile" 2>/dev/null || echo 0)
                                total_casks=$((total_casks + count))
                            elif [[ "$filename" == *"mas"* ]]; then
                                count=$(grep -c '^mas ' "$brewfile" 2>/dev/null || echo 0)
                                total_mas=$((total_mas + count))
                            fi
                            brewfile_count=$((brewfile_count + 1))
                        fi
                    done

                    # Get system info
                    local brew_info installed_formulae installed_casks
                    # sed -n '1p' (not head -n 1): head closes the pipe after the
                    # first line, and brew 6.x prints three — the resulting SIGPIPE
                    # is fatal under `set -euo pipefail`. sed drains the stream.
                    brew_info=$(brew --version 2>/dev/null | sed -n '1p')
                    installed_formulae=$(brew list --formula 2>/dev/null | wc -l | tr -d ' ')
                    installed_casks=$(brew list --cask 2>/dev/null | wc -l | tr -d ' ')

                    $log_output "    - 📊 $brew_info"
                    $log_output "    - 📦 Split Brewfiles: $total_formulae formulae, $total_casks casks, $total_mas mas ($brewfile_count files)"
                    $log_output "    - 🏠 Installed: $installed_formulae formulae, $installed_casks casks"
                    $log_output "    - ✅ Brewfile.* structure validated"
                    PACKAGE_PASSED+=("$pm_name (Brewfile.* split)")
                    checked_packages=$((checked_packages + 1))
                fi
                ;;

            pip)
                if [[ -f "$pm_dir/requirements.txt" ]]; then
                    local pip_cmd="pip3"
                    command -v pip3 >/dev/null 2>&1 || pip_cmd="pip"

                    # Count packages in requirements.txt
                    local req_count
                    req_count=$(grep -cvE '^(#|$)' "$pm_dir/requirements.txt" 2>/dev/null | tr -d ' ')

                    if command -v "$pip_cmd" >/dev/null 2>&1; then
                        # Get pip info and installed packages count
                        local pip_info installed_count
                        pip_info=$($pip_cmd --version 2>/dev/null || echo "pip version unknown")
                        installed_count=$($pip_cmd list --user 2>/dev/null | tail -n +3 | wc -l | tr -d ' ')

                        $log_output "    - 📊 $pip_info"
                        $log_output "    - 📦 requirements.txt: $req_count packages"
                        $log_output "    - 🏠 Installed (user): $installed_count packages"
                        $log_output "    - ✅ pip available for requirements.txt"
                        PACKAGE_PASSED+=("$pm_name (requirements.txt)")
                    else
                        $log_output "    - 📦 requirements.txt: $req_count packages"
                        $log_output "    - ⚠️  pip not available"
                        WARNINGS+=("$pm_name: pip not available")
                        PACKAGE_FAILED+=("$pm_name (pip not available)")
                        failed_packages=$((failed_packages + 1))
                    fi
                    checked_packages=$((checked_packages + 1))
                fi
                ;;

            npm)
                if [[ -f "$pm_dir/packages.txt" ]]; then
                    # Count packages in packages.txt
                    local npm_count
                    npm_count=$(grep -cvE '^(#|$)' "$pm_dir/packages.txt" 2>/dev/null | tr -d ' ')

                    if command -v npm >/dev/null 2>&1; then
                        # Get npm info and global packages count
                        local npm_info node_info installed_count
                        npm_info=$(npm --version 2>/dev/null | sed 's/^/npm v/' || echo "npm version unknown")
                        node_info=$(node --version 2>/dev/null | sed 's/^/Node /' || echo "Node version unknown")
                        installed_count=$(npm list -g --depth=0 2>/dev/null | grep -c '^├──\|^└──' || echo "0")

                        $log_output "    - 📊 $npm_info, $node_info"
                        $log_output "    - 📦 packages.txt: $npm_count packages"
                        $log_output "    - 🏠 Installed (global): $installed_count packages"
                        $log_output "    - ✅ npm available for packages.txt"
                        PACKAGE_PASSED+=("$pm_name (packages.txt)")
                    else
                        $log_output "    - 📦 packages.txt: $npm_count packages"
                        $log_output "    - ⚠️  npm not available"
                        WARNINGS+=("$pm_name: npm not available")
                        PACKAGE_FAILED+=("$pm_name (npm not available)")
                        failed_packages=$((failed_packages + 1))
                    fi
                    checked_packages=$((checked_packages + 1))
                fi
                ;;

            apt|pacman)
                if [[ -f "$pm_dir/packages.txt" ]]; then
                    # Count packages in packages.txt
                    local pkg_count
                    pkg_count=$(grep -cvE '^(#|$)' "$pm_dir/packages.txt" 2>/dev/null | tr -d ' ')

                    if command -v "$pm_name" >/dev/null 2>&1; then
                        # Get package manager info
                        local pm_info=""
                        local installed_count
                        if [[ "$pm_name" == "apt" ]]; then
                            pm_info=$(apt --version 2>/dev/null | head -1 || echo "apt version unknown")
                            installed_count=$(dpkg -l 2>/dev/null | grep -c '^ii' | tr -d ' ')
                            $log_output "    - 📊 $pm_info"
                            $log_output "    - 📦 packages.txt: $pkg_count packages"
                            $log_output "    - 🏠 Installed: $installed_count packages"
                        elif [[ "$pm_name" == "pacman" ]]; then
                            pm_info=$(pacman --version 2>/dev/null | head -1 || echo "pacman version unknown")
                            installed_count=$(pacman -Q 2>/dev/null | wc -l | tr -d ' ')
                            $log_output "    - 📊 $pm_info"
                            $log_output "    - 📦 packages.txt: $pkg_count packages"
                            $log_output "    - 🏠 Installed: $installed_count packages"
                        fi
                        $log_output "    - ✅ $pm_name available for packages.txt"
                        PACKAGE_PASSED+=("$pm_name (packages.txt)")
                    else
                        $log_output "    - 📦 packages.txt: $pkg_count packages"
                        $log_output "    - ⚠️  $pm_name not available"
                        WARNINGS+=("$pm_name: not available")
                        PACKAGE_FAILED+=("$pm_name (not available)")
                        failed_packages=$((failed_packages + 1))
                    fi
                    checked_packages=$((checked_packages + 1))
                fi
                ;;

            gem)
                if [[ -f "$pm_dir/Gemfile" ]]; then
                    # Count gems in Gemfile
                    local gem_count
                    gem_count=$(grep -c "^gem " "$pm_dir/Gemfile" 2>/dev/null || echo 0)
                    # Strip any newlines or carriage returns from grep output
                    gem_count="${gem_count//[$'\r\n']/}"

                    if command -v gem >/dev/null 2>&1; then
                        # Get Ruby and gem info
                        local ruby_info gem_info installed_count
                        ruby_info=$(ruby --version 2>/dev/null | cut -d' ' -f1-2 || echo "Ruby version unknown")
                        gem_info=$(gem --version 2>/dev/null | sed 's/^/RubyGems v/' || echo "RubyGems version unknown")
                        installed_count=$(gem list 2>/dev/null | wc -l | tr -d ' ')

                        $log_output "    - 📊 $ruby_info, $gem_info"
                        $log_output "    - 📦 Gemfile: $gem_count gems"
                        $log_output "    - 🏠 Installed: $installed_count gems"
                        $log_output "    - ✅ gem available for Gemfile"
                        PACKAGE_PASSED+=("$pm_name (Gemfile)")
                    else
                        $log_output "    - 📦 Gemfile: $gem_count gems"
                        $log_output "    - ⚠️  gem not available"
                        WARNINGS+=("$pm_name: gem not available")
                        PACKAGE_FAILED+=("$pm_name (gem not available)")
                        failed_packages=$((failed_packages + 1))
                    fi
                    checked_packages=$((checked_packages + 1))
                fi
                ;;

            mas)
                # Like brew-cask, the mas/ machine-class dir is just a marker
                # that makes mas a detected PM; the apps are declared as
                # `mas "Name", id: N` lines in brew/Brewfile.
                local mas_declared mas_installed
                mas_declared=$(grep -c '^mas ' "$machine_dir/brew/Brewfile" 2>/dev/null || echo 0)
                mas_declared="${mas_declared//[$'\r\n']/}"
                mas_installed=$(mas list 2>/dev/null | wc -l | tr -d ' ')
                $log_output "    - 📦 Brewfile: ${mas_declared:-0} Mac App Store apps"
                $log_output "    - 🏠 Installed: ${mas_installed:-0} apps"
                PACKAGE_PASSED+=("$pm_name (via brew Brewfile)")
                checked_packages=$((checked_packages + 1))
                ;;

            brew-cask)
                # The brew-cask/ machine-class dir is intentionally empty:
                # casks are declared in brew/Brewfile and already counted under
                # `brew` above. brew-cask exists as its own PM so that
                # `brew outdated --cask --greedy` runs, which catches greedy
                # and auto-updating casks that plain `brew outdated` misses.
                $log_output "    - ℹ️  Casks declared in brew/Brewfile (counted under brew)"
                PACKAGE_PASSED+=("$pm_name (via brew Brewfile)")
                checked_packages=$((checked_packages + 1))
                ;;

            *)
                $log_output "    - ℹ️  Health check not implemented for $pm_name"
                ;;
        esac
    done

    if [ $checked_packages -gt 0 ]; then
        if [ $failed_packages -eq 0 ]; then
            $log_output "  • ✅ All $checked_packages package managers healthy"
        else
            $log_output "  • ⚠️  $failed_packages of $checked_packages package managers have issues"
        fi
    else
        $log_output "  • ℹ️  No package managers configured for health checking"
    fi

    # Check for disabled package managers
    _check_disabled_package_managers "$log_output"

    $log_output
}

# Check for disabled package managers
# Usage: _check_disabled_package_managers log_output
_check_disabled_package_managers() {
    local log_output="$1"

    # Check if any package managers are disabled
    if [[ -n "${DOTFILES_PM_DISABLED:-}" ]]; then
        $log_output "🔧 Disabled Package Managers"
        $log_output "  • ⚠️  The following package managers are disabled:"
        $log_output "    - $DOTFILES_PM_DISABLED"
        $log_output "  • 💡 This should only be temporary for debugging"
        $log_output "  • 💡 To re-enable: unset DOTFILES_PM_DISABLED"
        $log_output
    fi
}

# Legacy TOML-based functions removed - now using native package management

# =============================================================================
# HEALTH CHECK FUNCTIONS
# =============================================================================

# Main health check function
# Usage: dotfiles_check_health [--verbose] [--log <file>]
dotfiles_check_health() {
    local VERBOSE=false
    local LOG_FILE=""

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case $1 in
            --log)
                LOG_FILE="$2"
                shift 2
                ;;
            -v|--verbose)
                VERBOSE=true
                shift
                ;;
            *)
                echo "Unknown option: $1"
                echo "Usage: dotfiles_check_health [--log <file>] [-v|--verbose]"
                return 1
                ;;
        esac
    done

    # Logging function
    log_output() {
        echo "$@"
        if [[ -n "$LOG_FILE" ]]; then
            echo "$@" >> "$LOG_FILE"
        fi
    }

    # If logging, add header with timestamp
    if [[ -n "$LOG_FILE" ]]; then
        {
            echo "========================================"
            echo "Dotfiles Health Check Log"
            echo "Date: $(date)"
            echo "========================================"
            echo
        } > "$LOG_FILE"
    fi

    log_output "🏥 Dotfiles Health Check"
    log_output "========================"
    log_output

    # Owned here, initialized once, before anything can contribute to them.
    WARNINGS=()
    ERRORS=()

    _check_git_status log_output
    _check_stow_availability log_output
    _check_ssh_config_permissions log_output
    _check_file_associations log_output
    _check_package_health log_output

    log_output "🔍 Checking symlinks..."
    _categorize_symlinks
    log_output "🔍 Found ${#BROKEN_LINKS[@]} broken symlinks"

    # Generate health status
    log_output
    log_output "📊 Health Check Summary"
    log_output "======================"

    local HEALTH_STATUS="HEALTHY"
    local HEALTH_MESSAGE=""

    if [[ ${#ERRORS[@]} -gt 0 ]]; then
        HEALTH_STATUS="CRITICAL"
        HEALTH_MESSAGE="System has critical issues that need attention"
    elif [[ ${#OLD_LINKS[@]} -gt 0 ]] && [[ ${#NEW_LINKS[@]} -gt 0 ]]; then
        HEALTH_STATUS="MIXED"
        HEALTH_MESSAGE="System is in a mixed state (partial migration)"
    elif [[ ${#OLD_LINKS[@]} -gt 0 ]] && [[ ${#NEW_LINKS[@]} -eq 0 ]]; then
        HEALTH_STATUS="LEGACY"
        HEALTH_MESSAGE="System is using legacy configuration structure"
    elif [[ ${#WARNINGS[@]} -gt 0 ]]; then
        HEALTH_STATUS="WARNING"
        HEALTH_MESSAGE="System is functional but has warnings"
    elif [[ ${#NEW_LINKS[@]} -lt 5 ]]; then
        HEALTH_STATUS="EMPTY"
        HEALTH_MESSAGE="Few dotfiles configurations found - system needs stowing"
    else
        HEALTH_MESSAGE="All systems operational"
    fi

    # Display status with appropriate emoji
    case $HEALTH_STATUS in
        "HEALTHY")
            log_output "💚 Status: $HEALTH_STATUS - $HEALTH_MESSAGE"
            ;;
        "WARNING")
            log_output "💛 Status: $HEALTH_STATUS - $HEALTH_MESSAGE"
            ;;
        "LEGACY"|"MIXED"|"EMPTY")
            log_output "🟠 Status: $HEALTH_STATUS - $HEALTH_MESSAGE"
            ;;
        "CRITICAL")
            log_output "🔴 Status: $HEALTH_STATUS - $HEALTH_MESSAGE"
            ;;
    esac

    # Display detailed findings
    if [[ ${#ERRORS[@]} -gt 0 ]]; then
        log_output
        log_output "❌ Errors (${#ERRORS[@]}):"
        # Sort errors for consistency
        while IFS= read -r error; do
            log_output "  • $error"
        done < <(printf '%s\n' "${ERRORS[@]}" | sort)
    fi

    if [[ ${#WARNINGS[@]} -gt 0 ]]; then
        log_output
        log_output "⚠️  Warnings (${#WARNINGS[@]}):"
        # Sort warnings for consistency
        while IFS= read -r warning; do
            log_output "  • $warning"
        done < <(printf '%s\n' "${WARNINGS[@]}" | sort)
    fi

    log_output
    log_output "📈 Configuration Statistics"
    log_output "  • Current system links: ${#NEW_LINKS[@]}"
    log_output "  • Legacy system links: ${#OLD_LINKS[@]}"
    log_output "  • Broken links: ${#BROKEN_LINKS[@]}"

    # Provide recommendations
    if [[ "$HEALTH_STATUS" != "HEALTHY" ]]; then
        log_output
        log_output "💡 Recommendations:"

        case $HEALTH_STATUS in
            "LEGACY")
                log_output "  • Run migration to update to new configuration structure"
                local platform="${DOTFILES_PLATFORM:-osx}"
                log_output "  • Use: just stow $platform stow-basic-force"
                ;;
            "MIXED")
                log_output "  • Complete migration to resolve mixed state"
                log_output "  • Check which packages need updating"
                ;;
            "EMPTY")
                log_output "  • Run initial setup to configure dotfiles"
                log_output "  • Use: just stow"
                ;;
            "CRITICAL")
                log_output "  • Fix broken symlinks and critical errors first"
                log_output "  • Use: just cleanup-broken-links-remove"
                ;;
        esac
    fi

    # Verbose mode - show detailed package results and links if requested
    if [[ "$VERBOSE" == "true" ]]; then
        # Show package health details (sorted alphabetically)
        if [[ ${#PACKAGE_PASSED[@]} -gt 0 ]]; then
            log_output
            log_output "✅ Packages Passed (${#PACKAGE_PASSED[@]}):"
            # Sort alphabetically to make duplicates easier to spot
            while IFS= read -r package; do
                log_output "  • $package"
            done < <(printf '%s\n' "${PACKAGE_PASSED[@]}" | sort)
        fi

        if [[ ${#PACKAGE_FAILED[@]} -gt 0 ]]; then
            log_output
            log_output "❌ Packages Failed (${#PACKAGE_FAILED[@]}):"
            # Sort alphabetically to make duplicates easier to spot
            while IFS= read -r package; do
                log_output "  • $package"
            done < <(printf '%s\n' "${PACKAGE_FAILED[@]}" | sort)
        fi

        # Show symlink details
        if [[ ${#OLD_LINKS[@]} -gt 0 ]]; then
            log_output
            log_output "📋 Legacy Links:"
            # Sort alphabetically for consistency
            while IFS= read -r link; do
                log_output "  $link"
            done < <(printf '%s\n' "${OLD_LINKS[@]}" | sort)
        fi

        if [[ ${#NEW_LINKS[@]} -gt 0 ]]; then
            log_output
            log_output "📋 Current System Links:"
            # Sort alphabetically for consistency
            while IFS= read -r link; do
                log_output "  $link"
            done < <(printf '%s\n' "${NEW_LINKS[@]}" | sort)
        fi
    fi

    # Show log file location at the end for easy access
    if [[ -n "$LOG_FILE" ]]; then
        log_output
        log_output "📄 Full log saved to: $LOG_FILE"
    fi

    # Return appropriate exit code
    case $HEALTH_STATUS in
        "HEALTHY"|"WARNING"|"EMPTY")
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

_check_git_status() {
    local log_output="$1"

    # .git is a directory in a clone but a "gitdir:" file in a worktree (and in a
    # submodule checkout); -e accepts both, and git confirms it is a usable repo.
    if [[ -e "$DOTFILES_DIR/.git" ]] && git -C "$DOTFILES_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        cd "$DOTFILES_DIR"
        local branch git_status
        branch=$(git branch --show-current 2>/dev/null || echo "unknown")
        git_status=$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')

        $log_output "📍 Repository Information"
        $log_output "  • Directory: $DOTFILES_DIR"
        $log_output "  • Branch: $branch"

        if [[ "$git_status" -gt 0 ]]; then
            $log_output "  • ⚠️  Uncommitted changes: $git_status files"
            WARNINGS+=("Repository has $git_status uncommitted changes")
        else
            $log_output "  • ✅ Working tree clean"
        fi

        # Check if configs directory exists
        if [[ -d "$DOTFILES_DIR/configs" ]]; then
            $log_output "  • ✅ Configs directory exists"
        else
            $log_output "  • ❌ Configs directory missing"
            ERRORS+=("Configs directory not found at $DOTFILES_DIR/configs")
        fi
    else
        if [[ -z "${TEST_MODE:-}" ]]; then
            ERRORS+=("Not a git repository: $DOTFILES_DIR")
        else
            $log_output "📍 Repository Information (Test Mode)"
            $log_output "  • Directory: $DOTFILES_DIR"
            # Still check if configs directory exists
            if [[ -d "$DOTFILES_DIR/configs" ]]; then
                $log_output "  • ✅ Configs directory exists"
            else
                $log_output "  • ❌ Configs directory missing"
                ERRORS+=("Configs directory not found at $DOTFILES_DIR/configs")
            fi
        fi
    fi
    $log_output
}

_check_stow_availability() {
    local log_output="$1"

    if command -v stow &> /dev/null; then
        $log_output "🔧 Tools"
        $log_output "  • ✅ GNU Stow: $(stow --version | head -1)"
    else
        $log_output "🔧 Tools"
        $log_output "  • ❌ GNU Stow: not found"
        ERRORS+=("GNU Stow is not installed")
    fi

    if command -v just &> /dev/null; then
        $log_output "  • ✅ Just: $(just --version)"
    else
        $log_output "  • ⚠️  Just: not found (optional but recommended)"
        WARNINGS+=("Just command runner not installed")
    fi

    _check_binaries_execute "$log_output"
    $log_output
}

# Verify that key binaries don't merely EXIST but actually execute.
#
# `command -v` only proves a file sits on PATH. A Homebrew binary linked against
# a dependency's shared library keeps sitting there quite happily after that
# dependency's soname changes — and fails at exec time with a dyld error.
#
# Observed 2026-09-01: `just upgrade` bumped tree-sitter 0.26.13 → 0.27.0,
# replacing libtree-sitter.0.26.dylib. emacs-mac-exp@31 is a --HEAD build linked
# against .0.26, so `emacs` stopped launching entirely. Every existing check
# still reported HEALTHY, because nothing ever ran the binaries.
#
# This is most acute for --HEAD/source builds (emacs-mac-exp@31), which pin to
# whatever ABI existed at build time and are not rebuilt when a dependency moves.
_check_binaries_execute() {
    local log_output="$1"

    # "<command>:<version-flag>:<severity>"; severity is error|warn.
    local checks=(
        "emacs:--version:error"
        "nvim:--version:error"
        "git:--version:error"
        "rg:--version:warn"
        "fd:--version:warn"
    )

    local entry cmd flag severity err
    local checked=0 broken=0

    for entry in "${checks[@]}"; do
        cmd="${entry%%:*}"
        flag="${entry#*:}"; flag="${flag%%:*}"
        severity="${entry##*:}"

        # Absent is a different question (package management owns that);
        # this check is only about present-but-non-functional.
        command -v "$cmd" >/dev/null 2>&1 || continue
        checked=$((checked + 1))

        if "$cmd" "$flag" >/dev/null 2>&1; then
            continue
        fi

        broken=$((broken + 1))
        # First stderr line is the useful part (e.g. the dyld "Library not
        # loaded" line). sed -n 1p rather than head -n 1: head closes the pipe
        # and the resulting SIGPIPE is fatal under `set -euo pipefail`.
        err=$("$cmd" "$flag" 2>&1 >/dev/null | sed -n '1p' || true)
        [[ -z "$err" ]] && err="exited non-zero with no diagnostic"

        if [[ "$severity" == "error" ]]; then
            $log_output "  • ❌ $cmd: on PATH but does not execute"
            $log_output "       $err"
            ERRORS+=("$cmd is installed but fails to run: $err")
        else
            $log_output "  • ⚠️  $cmd: on PATH but does not execute"
            $log_output "       $err"
            WARNINGS+=("$cmd is installed but fails to run: $err")
        fi
    done

    if [[ $broken -eq 0 ]]; then
        $log_output "  • ✅ Binaries execute: $checked/$checked checked launch cleanly"
    else
        $log_output "  • 💡 A binary that is present but won't launch usually means a"
        $log_output "       dependency's shared library moved. Rebuild it against the"
        $log_output "       current dependencies (for emacs: just upgrade-emacs-mac-exp)."
    fi
}

_check_ssh_config_permissions() {
    local log_output="$1"

    $log_output "🔐 Security Checks"

    # Check SSH config permissions (follow symlinks to check actual file)
    if [[ -f "$TEST_HOME/.ssh/config" ]] || [[ -L "$TEST_HOME/.ssh/config" ]]; then
        local perms
        if [[ "$OSTYPE" == "darwin"* ]]; then
            perms=$(stat -f "%Lp" -L "$TEST_HOME/.ssh/config" 2>/dev/null)
        else
            perms=$(stat -c "%a" -L "$TEST_HOME/.ssh/config" 2>/dev/null)
        fi

        # SSH requires config to be readable only by owner (600 or 644)
        # Group and world write permissions are not allowed
        if [[ "$perms" == "600" ]] || [[ "$perms" == "644" ]]; then
            $log_output "  • ✅ SSH config permissions: $perms (secure)"
        else
            # Check if group/world writable (security issue)
            local group_write world_write
            group_write=$(echo "$perms" | cut -c2)
            world_write=$(echo "$perms" | cut -c3)
            # Validate we got valid permission digits before comparison
            if [[ -n "$group_write" ]] && [[ -n "$world_write" ]] && \
               [[ "$group_write" =~ ^[0-7]$ ]] && [[ "$world_write" =~ ^[0-7]$ ]]; then
                if [[ "$group_write" -ge 2 ]] || [[ "$world_write" -ge 2 ]]; then
                    $log_output "  • ❌ SSH config permissions: $perms (insecure - group/world writable)"
                    ERRORS+=("SSH config has insecure permissions: $perms (should be 600 or 644)")
                else
                    $log_output "  • ⚠️  SSH config permissions: $perms (unusual but may work)"
                    WARNINGS+=("SSH config has unusual permissions: $perms (recommend 600)")
                fi
            else
                $log_output "  • ⚠️  SSH config permissions: $perms (unable to validate - unusual format)"
                WARNINGS+=("SSH config has unusual permissions format: $perms")
            fi
        fi
    else
        $log_output "  • ℹ️  SSH config not found (not yet stowed)"
    fi
    _check_gnupg_links "$log_output"
    $log_output
}

# ~/.gnupg entries (other than gpg.conf / gpg-agent.conf) that link into the repo:
# GnuPG would write private keys into a git checkout. See scripts/gnupg/check-links.sh.
_check_gnupg_links() {
    local log_output="$1" stray line checker
    # Next to this library, not under DOTFILES_DIR: tests point DOTFILES_DIR at a fake repo.
    checker="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/gnupg/check-links.sh"
    if stray=$(GNUPGHOME="${GNUPGHOME:-$TEST_HOME/.gnupg}" HOME="$TEST_HOME" DOTFILES_DIR="$DOTFILES_DIR" \
            bash "$checker"); then
        $log_output "  • ✅ ~/.gnupg keeps its data local (only gpg.conf/gpg-agent.conf link into dotfiles)"
        return 0
    fi
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        $log_output "  • ❌ GnuPG data links into dotfiles: $line"
        ERRORS+=("GnuPG data links into the dotfiles repo (keys would be written there): $line")
    done <<< "$stray"
}

# Check macOS file associations against ~/.config/duti/defaults.duti
# macOS-only; skips gracefully on other platforms.
_check_file_associations() {
    local log_output="$1"

    # macOS-only
    [[ "$OSTYPE" == "darwin"* ]] || return 0

    local config="$TEST_HOME/.config/duti/defaults.duti"
    if [[ ! -f "$config" ]]; then
        # No config = nothing to check. Silent skip (not a warning — user may not
        # care about codifying file-associations yet).
        return 0
    fi

    $log_output "📎 macOS File Associations"

    # Need swift to query LaunchServices natively. If unavailable, degrade to
    # a warning rather than blocking the whole health check.
    if ! command -v swift &> /dev/null; then
        $log_output "  • ⚠️  swift not available — cannot verify file-association state"
        WARNINGS+=("swift not available; skipping file-association drift check")
        $log_output
        return 0
    fi

    # Parse rules from config into two parallel arrays.
    local targets=()
    local specs=()
    local line target_bundle ut_or_ext
    while IFS= read -r line; do
        case "$line" in
            \#*|"") continue ;;
        esac
        # shellcheck disable=SC2086
        set -- $line
        [[ $# -ge 2 ]] || continue
        target_bundle="$1"
        ut_or_ext="$2"
        targets+=("$target_bundle")
        specs+=("$ut_or_ext")
    done < "$config"

    local rule_count=${#specs[@]}
    if [[ $rule_count -eq 0 ]]; then
        $log_output "  • ℹ️  No rules configured in $config"
        $log_output
        return 0
    fi

    # Query all current handlers in a single swift invocation for speed.
    # Input: one spec per line on stdin. Output: one handler per line (empty if none).
    local swift_script='
import Foundation
import UniformTypeIdentifiers
import CoreServices

while let spec = readLine() {
    var uti: String? = nil
    if spec.hasPrefix(".") {
        let ext = String(spec.dropFirst())
        uti = UTType(filenameExtension: ext)?.identifier
    } else {
        uti = spec
    }
    guard let uti = uti else { print(""); continue }
    if let h = LSCopyDefaultRoleHandlerForContentType(uti as CFString, .all)?.takeRetainedValue() as String? {
        print(h)
    } else {
        print("")
    }
}
'
    local handlers_output
    handlers_output=$(printf '%s\n' "${specs[@]}" | swift -e "$swift_script" 2>/dev/null)

    # Read the swift output back into an array in the same order as specs.
    local handlers=()
    while IFS= read -r line; do
        handlers+=("$line")
    done <<< "$handlers_output"

    local drift_count=0
    local drift_lines=()
    local i
    for (( i=0; i<rule_count; i++ )); do
        local spec="${specs[$i]}"
        local target="${targets[$i]}"
        local current="${handlers[$i]:-}"

        if [[ -z "$current" ]]; then
            drift_lines+=("  • ⚠️  $spec → <no handler> (config wants: $target)")
            drift_count=$((drift_count + 1))
        elif [[ "$current" != "$target" ]]; then
            drift_lines+=("  • ⚠️  $spec → $current (config wants: $target)")
            drift_count=$((drift_count + 1))
        fi
    done

    if [[ $drift_count -eq 0 ]]; then
        $log_output "  • ✅ All $rule_count file-association rule(s) in sync"
    else
        for line in "${drift_lines[@]}"; do
            $log_output "$line"
        done
        $log_output "  • 💡 Fix: just apply-file-associations"
        WARNINGS+=("$drift_count file-association rule(s) drifted from config; run 'just apply-file-associations'")
    fi
    $log_output
}

# =============================================================================
# CLEANUP FUNCTIONS
# =============================================================================

# Main cleanup function
# Usage: dotfiles_cleanup_broken_links [--remove]
dotfiles_cleanup_broken_links() {
    local DRY_RUN=true

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case $1 in
            --remove)
                DRY_RUN=false
                shift
                ;;
            --help|-h)
                echo "Usage: dotfiles_cleanup_broken_links [--remove]"
                echo "  Find and optionally remove broken symlinks in home directory"
                echo "  By default runs in dry-run mode (just lists broken links)"
                echo "  Use --remove to actually delete broken symlinks"
                return 0
                ;;
            *)
                echo "Unknown option: $1"
                return 1
                ;;
        esac
    done

    echo "🔍 Finding broken symlinks..."
    echo

    # Use shared detection logic, filtering to only dotfiles-related
    _find_broken_symlinks true

    if [[ ${#FOUND_BROKEN_SYMLINKS[@]} -eq 0 ]]; then
        echo "✅ No broken symlinks found!"
        return 0
    fi

    echo "Found ${#FOUND_BROKEN_SYMLINKS[@]} broken symlinks:"
    echo

    # Display broken links (sorted for consistency)
    while IFS= read -r link; do
        target=$(readlink "$link" 2>/dev/null || echo "[unreadable]")
        echo "  ❌ $link -> $target"
    done < <(printf '%s\n' "${FOUND_BROKEN_SYMLINKS[@]}" | sort)

    echo

    if [[ "$DRY_RUN" == "true" ]]; then
        echo "ℹ️  This was a dry run. Use 'just cleanup-broken-links-remove' to delete these broken symlinks."
    else
        echo "⚠️  Removing broken symlinks..."
        removed_count=0

        for link in "${FOUND_BROKEN_SYMLINKS[@]}"; do
            if rm "$link" 2>/dev/null; then
                echo "  ✓ Removed: $link"
                removed_count=$((removed_count + 1))
            else
                echo "  ✗ Failed to remove: $link"
            fi
        done

        echo
        echo "🧹 Removed $removed_count broken symlinks"
    fi

    return 0
}

# =============================================================================
# INITIALIZATION
# =============================================================================

# Export functions for use when sourced
export -f dotfiles_check_health
export -f dotfiles_cleanup_broken_links

# =============================================================================
# MAIN - Run when executed directly (not sourced)
# =============================================================================

# Run health check if script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    dotfiles_check_health "$@"
fi
