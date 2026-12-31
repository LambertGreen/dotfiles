#!/usr/bin/env bash
# Onetime setup tasks - macOS specific
#
# Prerequisites:
#   - Must source ~/.onetimesetup.sh first (provides infrastructure)
#   - macOS specific: defaults, ssh-add --apple-use-keychain
#
# Test hook for brother instances on macOS:
#   source ~/.onetimesetup.sh && source ~/.onetimesetup_osx.sh
#   LGREEN_ONETIMESETUP_DRYRUN=1 lgreen_onetimesetup_run_all

# =============================================================================
# macOS-Specific Tasks
# =============================================================================

lgreen_onetimesetup_macos_ssh_keychain() {
    _onetimesetup_log "==> macOS SSH Keychain Integration"

    local added_count=0
    local key

    for key in "$HOME"/.ssh/id_*; do
        # Skip public keys and backup files
        case "$key" in
            *.pub) continue ;;
            *.BAK) continue ;;
            *.bak) continue ;;
            *.old) continue ;;
        esac

        # Skip if not a file
        [ -f "$key" ] || continue

        # Already loaded in the agent: nothing to add (keeps a re-run from
        # prompting for passphrases).
        local fp
        fp=$(ssh-keygen -lf "$key.pub" 2>/dev/null | awk '{ print $2 }')
        if [ -n "$fp" ] && ssh-add -l 2>/dev/null | grep -qF "$fp"; then
            _onetimesetup_log "  ✓ $(basename "$key") already in the agent"
            added_count=$((added_count + 1))
            continue
        fi

        if _onetimesetup_is_dryrun; then
            _onetimesetup_log "  DRYRUN: Would add $key to macOS Keychain"
            added_count=$((added_count + 1))
        else
            _onetimesetup_log "  Adding $(basename "$key") to macOS Keychain..."
            if ssh-add --apple-use-keychain "$key" 2>&1; then
                added_count=$((added_count + 1))
            else
                _onetimesetup_log "  ⚠ Failed to add $(basename "$key") (may need passphrase)"
            fi
        fi
    done

    if [ $added_count -gt 0 ]; then
        _onetimesetup_log "  ✓ Processed $added_count SSH keys"
    else
        _onetimesetup_log "  ⚠ No SSH keys found in ~/.ssh/"
    fi

    lgreen_onetimesetup_record_task "macos_ssh_keychain"
}

lgreen_onetimesetup_macos_finder() {
    _onetimesetup_log "==> macOS Finder Configuration"

    # Already set: skip, so a re-run doesn't restart Finder.
    case "$(defaults read com.apple.finder AppleShowAllFiles 2>/dev/null)" in
        1|TRUE|true|YES|yes)
            _onetimesetup_log "  ✓ Already shows hidden files"
            lgreen_onetimesetup_record_task "macos_finder"
            return 0
            ;;
    esac

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would run: defaults write com.apple.finder AppleShowAllFiles TRUE"
        _onetimesetup_log "  DRYRUN: Would run: killall Finder"
    else
        defaults write com.apple.finder AppleShowAllFiles TRUE
        killall Finder 2>/dev/null || true
    fi

    _onetimesetup_log "  ✓ Finder configured to show hidden files"
    lgreen_onetimesetup_record_task "macos_finder"
}

# Scrolling: no task. Natural is the macOS default (trackpad); Mos (Brewfile
# cask) reverses only the mouse wheel with its default settings. Mos's first
# launch (Accessibility, Launch at login) is manual. See ONETIMESETUP_PLAN.md.
# Keep Mos's own "hide status bar icon" off (com.caldis.Mos hideStatusItem false):
# Thaw (Brewfile) hides it instead, so it stays reachable from the Thaw Bar.

# Trackpad tap to click: OFF. That is the macOS default, so on a stock Mac this
# step writes nothing. It is here because Lambert tried it on (2026-12) and
# liked it, but accidental taps kept clicking, so he turned it back off. This
# records that trial, so it isn't re-enabled after the downside is forgotten, and
# resets any Mac where it got switched on. Keys are the ones System Settings ->
# Trackpad -> Point & Click -> "Tap to click" holds (all 0 on greenbook after
# switching it off, macOS 27.2.1): Clicking in the built-in and Bluetooth
# trackpad domains, plus per-host -g com.apple.mouse.tapBehavior (1 = on).
# A reset applies from the next login.
_onetimesetup_tap_to_click_on() {
    [ "$(defaults read com.apple.AppleMultitouchTrackpad Clicking 2>/dev/null)" = "1" ] ||
        [ "$(defaults read com.apple.driver.AppleBluetoothMultitouch.trackpad Clicking 2>/dev/null)" = "1" ] ||
        [ "$(defaults -currentHost read -g com.apple.mouse.tapBehavior 2>/dev/null)" = "1" ]
}

lgreen_onetimesetup_macos_tap_to_click_off() {
    _onetimesetup_log "==> macOS trackpad tap to click -> off"

    if ! _onetimesetup_tap_to_click_on; then
        _onetimesetup_log "  ✓ Already off (Clicking and tapBehavior are 0 or unset)"
        lgreen_onetimesetup_record_task "macos_tap_to_click_off"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would set Clicking = false (AppleMultitouchTrackpad, AppleBluetoothMultitouch.trackpad)"
        _onetimesetup_log "  DRYRUN: Would set -currentHost -g com.apple.mouse.tapBehavior = 0"
        lgreen_onetimesetup_record_task "macos_tap_to_click_off"
        return 0
    fi

    defaults write com.apple.AppleMultitouchTrackpad Clicking -bool false
    defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad Clicking -bool false
    defaults -currentHost write -g com.apple.mouse.tapBehavior -int 0
    _onetimesetup_log "  ✓ Tap to click off; applies from the next login"

    lgreen_onetimesetup_record_task "macos_tap_to_click_off"
}

lgreen_onetimesetup_macos_minimap_font() {
    _onetimesetup_log "==> Installing Minimap Font"

    if ! command -v curl >/dev/null 2>&1; then
        _onetimesetup_log "  ⚠ curl not installed, skipping"
        return 0
    fi

    local font_dir="$HOME/Library/Fonts"
    local font_file="Minimap.ttf"
    local font_path="$font_dir/$font_file"

    if [ -f "$font_path" ]; then
        _onetimesetup_log "  ✓ Already installed: $font_path"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would create $font_dir"
        _onetimesetup_log "  DRYRUN: Would download to $font_path"
        lgreen_onetimesetup_record_task "macos_minimap_font"
        return 0
    fi

    _onetimesetup_log "  Creating fonts directory..."
    mkdir -p "$font_dir"

    _onetimesetup_log "  Downloading Minimap font..."
    if curl -fLo "$font_path" \
        "https://github.com/davestewart/minimap-font/raw/master/src/Minimap.ttf"; then

        _onetimesetup_log "  ✓ Minimap font installed: $font_path"
        lgreen_onetimesetup_record_task "macos_minimap_font"
    else
        _onetimesetup_log "  ✗ Download failed"
        return 1
    fi
}

lgreen_onetimesetup_macos_terminal() {
    _onetimesetup_log "==> macOS Terminal.app Configuration"

    local plist="$HOME/Library/Preferences/com.apple.Terminal.plist"
    local profile
    profile=$(defaults read com.apple.Terminal "Default Window Settings" 2>/dev/null)

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would set Terminal.app profile '$profile' to close on clean shell exit"
    else
        # shellExitAction: 0=don't close, 1=close if clean exit, 2=always close
        if [ -n "$profile" ] && [ -f "$plist" ]; then
            /usr/libexec/PlistBuddy -c "Set ':Window Settings:${profile}:shellExitAction' 1" "$plist" 2>/dev/null || \
            /usr/libexec/PlistBuddy -c "Add ':Window Settings:${profile}:shellExitAction' integer 1" "$plist" 2>/dev/null
        fi
        defaults write com.apple.Terminal shellExitAction -int 1
    fi

    _onetimesetup_log "  ✓ Terminal.app configured to close window on clean shell exit"
    lgreen_onetimesetup_record_task "macos_terminal"
}

# Screenshots go to the clipboard; screen recordings (which can't) save to
# ~/Pictures/Screenshots. The keys are what the Screenshot app (Cmd-Shift-5 ->
# Options) writes on macOS 27.2.1 after picking Clipboard by hand: split per-mode
# keys target-screenshot / target-screenrecording / location-screenrecording,
# plus the legacy target. That pick also dropped the legacy `location` key, so
# the check reads only the per-mode keys; `location` is still written for older
# macOS, which reads only target + location. target-screenrecording is left at
# its default (file).
_ONETIMESETUP_SCREENSHOT_DIR="$HOME/Pictures/Screenshots"

lgreen_onetimesetup_macos_screenshot() {
    _onetimesetup_log "==> macOS Screenshot target = Clipboard (recordings -> ~/Pictures/Screenshots)"

    local dir="$_ONETIMESETUP_SCREENSHOT_DIR"
    local target target_shot rec_loc
    target=$(defaults read com.apple.screencapture target 2>/dev/null)
    target_shot=$(defaults read com.apple.screencapture target-screenshot 2>/dev/null)
    rec_loc=$(defaults read com.apple.screencapture location-screenrecording 2>/dev/null)

    if [ "$target" = "clipboard" ] && [ "$target_shot" = "clipboard" ] && [ "$rec_loc" = "$dir" ]; then
        _onetimesetup_log "  ✓ Already set (screenshots -> clipboard, recordings -> $dir)"
        lgreen_onetimesetup_record_task "macos_screenshot"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would create $dir"
        _onetimesetup_log "  DRYRUN: Would set com.apple.screencapture target, target-screenshot = clipboard (were: ${target:-unset}, ${target_shot:-unset})"
        _onetimesetup_log "  DRYRUN: Would set com.apple.screencapture location, location-screenrecording = $dir"
        _onetimesetup_log "  DRYRUN: Would run: killall SystemUIServer"
        lgreen_onetimesetup_record_task "macos_screenshot"
        return 0
    fi

    mkdir -p "$dir"
    defaults write com.apple.screencapture target clipboard
    defaults write com.apple.screencapture target-screenshot clipboard
    defaults write com.apple.screencapture location "$dir"
    defaults write com.apple.screencapture location-screenrecording "$dir"
    killall SystemUIServer 2>/dev/null || true

    _onetimesetup_log "  ✓ Screenshots -> clipboard; recordings -> $dir"
    lgreen_onetimesetup_record_task "macos_screenshot"
}

# Caps Lock -> Control on the built-in keyboard, exactly as System Settings ->
# Keyboard -> Keyboard Shortcuts -> Modifier Keys writes it: a per-keyboard,
# per-host array under com.apple.keyboard.modifiermapping.<vendor>-<product>-0
# (Apple Silicon built-in keyboards report 0-0). macOS applies it at login; the
# hidutil call makes it live for the current session too. External keyboards are
# out of scope (the Dygma Raise does this in firmware). Hammerspoon's
# Keyboard module builds on it (tap Control = Esc). Karabiner/kanata are not
# used: not allowed on the work Mac, and their tap-hold is timing based.
# Values are what System Settings itself writes (verified on macOS 27.2.1 by diffing
# `defaults -currentHost export -g` around a manual toggle): "Control" in the Modifier
# Keys menu is Right Control (0xE4), not Left Control (0xE0). Matching it exactly
# keeps the step and a manual click idempotent with each other.
_ONETIMESETUP_HID_CAPSLOCK=30064771129      # 0x700000039
_ONETIMESETUP_HID_CONTROL=30064771300       # 0x7000000E4 (Right Control)

_ONETIMESETUP_BUILTIN_KBD_MATCH='{"Built-In":1,"PrimaryUsagePage":1,"PrimaryUsage":6}'

_onetimesetup_hid_mapping_dict() {
    printf '<dict><key>HIDKeyboardModifierMappingSrc</key><integer>%s</integer><key>HIDKeyboardModifierMappingDst</key><integer>%s</integer></dict>' "$1" "$2"
}

lgreen_onetimesetup_macos_capslock_control() {
    _onetimesetup_log "==> macOS Caps Lock -> Control (built-in keyboard)"

    # hidutil prints hex vendor/product IDs; the defaults key uses decimal.
    local ids vid pid
    ids=$(hidutil list --matching "$_ONETIMESETUP_BUILTIN_KBD_MATCH" 2>/dev/null |
        awk '/^0x/ { print $1, $2; exit }')
    if [ -z "$ids" ]; then
        _onetimesetup_log "  ⚠ No built-in keyboard found (desktop Mac?), skipping"
        return 0
    fi
    read -r vid pid <<< "$ids"

    local key
    key="com.apple.keyboard.modifiermapping.$((vid))-$((pid))-0"
    local src_caps=$_ONETIMESETUP_HID_CAPSLOCK
    local dst_ctrl=$_ONETIMESETUP_HID_CONTROL

    # Read the existing array; other keys' mappings (e.g. Option<->Command) are kept.
    local plist
    plist=$(mktemp -t onetimesetup-capslock) || return 1
    defaults -currentHost export -g "$plist"

    local i=0 src dst found=0 stale=0
    local -a keep_dicts=()
    local hid_pairs=""
    while src=$(/usr/libexec/PlistBuddy -c "Print :${key}:${i}:HIDKeyboardModifierMappingSrc" "$plist" 2>/dev/null); do
        dst=$(/usr/libexec/PlistBuddy -c "Print :${key}:${i}:HIDKeyboardModifierMappingDst" "$plist" 2>/dev/null)
        if [ "$src" = "$src_caps" ]; then
            if [ "$dst" = "$dst_ctrl" ] && [ $found -eq 0 ]; then
                found=1
            else
                stale=1   # duplicate, or Caps Lock mapped to something else
            fi
        else
            keep_dicts+=("$(_onetimesetup_hid_mapping_dict "$src" "$dst")")
            hid_pairs="${hid_pairs}{\"HIDKeyboardModifierMappingSrc\":${src},\"HIDKeyboardModifierMappingDst\":${dst}},"
        fi
        i=$((i + 1))
    done
    command rm -- "$plist"

    if [ $found -eq 1 ] && [ $stale -eq 0 ]; then
        _onetimesetup_log "  ✓ Already mapped ($key)"
        lgreen_onetimesetup_record_task "macos_capslock_control"
        return 0
    fi

    hid_pairs="${hid_pairs}{\"HIDKeyboardModifierMappingSrc\":${src_caps},\"HIDKeyboardModifierMappingDst\":${dst_ctrl}}"

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would write $key: Caps Lock -> Control (keeping ${#keep_dicts[@]} other mapping(s))"
        _onetimesetup_log "  DRYRUN: Would apply it live via hidutil on the built-in keyboard"
        lgreen_onetimesetup_record_task "macos_capslock_control"
        return 0
    fi

    defaults -currentHost write -g "$key" -array "${keep_dicts[@]}" \
        "$(_onetimesetup_hid_mapping_dict "$src_caps" "$dst_ctrl")"
    _onetimesetup_log "  ✓ Wrote $key: Caps Lock -> Control (kept ${#keep_dicts[@]} other mapping(s)); persists from next login"

    # Make it live for this session too, as System Settings does.
    if hidutil property --matching "$_ONETIMESETUP_BUILTIN_KBD_MATCH" \
        --set "{\"UserKeyMapping\":[${hid_pairs}]}" >/dev/null 2>&1; then
        _onetimesetup_log "  ✓ Applied live via hidutil"
    else
        _onetimesetup_log "  ⚠ hidutil live apply failed; log out and back in to apply"
    fi

    lgreen_onetimesetup_record_task "macos_capslock_control"
}

# Spotlight "Show Spotlight search" moves off Cmd-Space (Alfred owns it on every
# Mac) to Ctrl-Cmd-Space. Hyper (Ctrl-Opt-Shift-Cmd, Right Cmd in Hammerspoon) is
# reserved for Hammerspoon, whose fallback leader moved to Ctrl-Opt-Cmd-Space.
# Ctrl-Cmd-Space shadows the Edit menu's Emoji & Symbols; the Globe/fn key and
# fn-E still open it. Opt-Space was rejected: it shadows Emacs's M-SPC leader.
# Symbolic hotkey 64 = Show Spotlight search (65, the Finder search window,
# stays Cmd-Opt-Space). Parameters are (char, keycode, modifier mask):
# 32 = space, 49 = Space keycode, 1310720 = Ctrl 262144 + Cmd 1048576.
# activateSettings -u applies it without a logout (verified on macOS 27.2.1).
_ONETIMESETUP_SPOTLIGHT_PARAMS='[32,49,1310720]'

lgreen_onetimesetup_macos_spotlight_hotkey() {
    _onetimesetup_log "==> macOS Spotlight shortcut -> Ctrl-Cmd-Space"

    local plist="$HOME/Library/Preferences/com.apple.symbolichotkeys.plist"
    local enabled params
    enabled=$(plutil -extract AppleSymbolicHotKeys.64.enabled raw -o - "$plist" 2>/dev/null)
    params=$(plutil -extract AppleSymbolicHotKeys.64.value.parameters json -o - "$plist" 2>/dev/null)

    if [ "$enabled" = "true" ] && [ "$params" = "$_ONETIMESETUP_SPOTLIGHT_PARAMS" ]; then
        _onetimesetup_log "  ✓ Already set (hotkey 64 = $params)"
        lgreen_onetimesetup_record_task "macos_spotlight_hotkey"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would set symbolic hotkey 64 from ${params:-<default Cmd-Space>} to $_ONETIMESETUP_SPOTLIGHT_PARAMS"
        _onetimesetup_log "  DRYRUN: Would run: activateSettings -u"
        lgreen_onetimesetup_record_task "macos_spotlight_hotkey"
        return 0
    fi

    defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 64 \
        '<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>32</integer><integer>49</integer><integer>1310720</integer></array><key>type</key><string>standard</string></dict></dict>'
    /System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u
    _onetimesetup_log "  ✓ Spotlight is on Ctrl-Cmd-Space (was ${params:-default Cmd-Space})"

    lgreen_onetimesetup_record_task "macos_spotlight_hotkey"
}

# Spotlight's menu bar icon off (it stays on the keyboard: see the hotkey task
# above). Thaw (Brewfile) hides app icons with its Native method, which never
# hides Apple's own items, so Spotlight goes at the source. Keys are what System
# Settings -> Menu Bar -> Spotlight -> Don't Show writes on macOS 27.2.1 (found
# by diffing every defaults domain around the click): per-host
# com.apple.Spotlight MenuItemHidden, per-host com.apple.controlcenter
# Spotlight = 8 (don't show; Show writes 2), and the visibility key in
# com.apple.campo (Spotlight's bundle on 27) removed. Writing them and restarting
# ControlCenter hides the icon live, no logout (verified on macOS 27.2.1).
lgreen_onetimesetup_macos_spotlight_menubar() {
    _onetimesetup_log "==> macOS Spotlight menu bar icon -> hidden"

    local hidden cc
    hidden=$(defaults -currentHost read com.apple.Spotlight MenuItemHidden 2>/dev/null)
    cc=$(defaults -currentHost read com.apple.controlcenter Spotlight 2>/dev/null)

    if [ "$hidden" = "1" ] && [ "$cc" = "8" ]; then
        _onetimesetup_log "  ✓ Already hidden (MenuItemHidden=1, controlcenter Spotlight=8)"
        lgreen_onetimesetup_record_task "macos_spotlight_menubar"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would set MenuItemHidden ${hidden:-<unset>} -> 1, controlcenter Spotlight ${cc:-<unset>} -> 8"
        _onetimesetup_log "  DRYRUN: Would delete com.apple.campo 'NSStatusItem VisibleCC Item-0' and restart ControlCenter"
        lgreen_onetimesetup_record_task "macos_spotlight_menubar"
        return 0
    fi

    defaults -currentHost write com.apple.Spotlight MenuItemHidden -bool true
    defaults -currentHost write com.apple.controlcenter Spotlight -int 8
    defaults delete com.apple.campo "NSStatusItem VisibleCC Item-0" 2>/dev/null
    killall ControlCenter 2>/dev/null
    _onetimesetup_log "  ✓ Spotlight icon hidden (was MenuItemHidden=${hidden:-unset}, controlcenter Spotlight=${cc:-unset})"

    lgreen_onetimesetup_record_task "macos_spotlight_menubar"
}

# Finicky as the default browser, so every link opened from another app goes
# through ~/.finicky.js (lanes: Chrome = work, Chrome Beta = personal).
# Scriptable: `duti -s` for the http/https schemes and public.html.
# Manual: setting http makes macOS show a "keep <current> / use Finicky"
# dialog that only a human can answer. duti returns before the click, so this
# task records itself only once LaunchServices reports Finicky for https; until
# then a rerun retries.
_ONETIMESETUP_FINICKY_ID=se.johnste.finicky

lgreen_onetimesetup_macos_default_browser() {
    _onetimesetup_log "==> macOS Default Browser (Finicky)"

    if ! open -Ra Finicky 2>/dev/null; then
        _onetimesetup_log "  ⚠ Finicky.app not installed; skipping (brew cask finicky)"
        return 0
    fi
    if ! command -v duti >/dev/null 2>&1; then
        _onetimesetup_log "  ⚠ duti not installed; skipping (brew duti)"
        return 0
    fi

    if [ "$(duti -d https 2>/dev/null)" = "$_ONETIMESETUP_FINICKY_ID" ]; then
        _onetimesetup_log "  ✓ Finicky already handles https"
        lgreen_onetimesetup_record_task "macos_default_browser"
        return 0
    fi

    if _onetimesetup_is_dryrun; then
        _onetimesetup_log "  DRYRUN: Would run: duti -s $_ONETIMESETUP_FINICKY_ID http|https and public.html all"
        _onetimesetup_log "  DRYRUN: macOS would then ask to confirm the default-browser change"
        return 0
    fi

    duti -s "$_ONETIMESETUP_FINICKY_ID" http
    duti -s "$_ONETIMESETUP_FINICKY_ID" https
    duti -s "$_ONETIMESETUP_FINICKY_ID" public.html all

    if [ "$(duti -d https 2>/dev/null)" = "$_ONETIMESETUP_FINICKY_ID" ]; then
        _onetimesetup_log "  ✓ Finicky is the default browser"
        lgreen_onetimesetup_record_task "macos_default_browser"
    else
        _onetimesetup_log "  ⚠ MANUAL: click 'Use \"Finicky\"' in the macOS dialog, then rerun to record"
    fi
}

# Apps that need one GUI first run: a Brewfile/mas line installs them but never
# starts them, and some keep their setup where no script can write it (Irvue is
# sandboxed). Until an app's probe passes it stays "pending" in the marker, and
# `just onetimesetup` and `just git-sync` keep saying what to do. Only installed
# apps are checked, so one list serves every Mac class. ONETIMESETUP_PLAN.md §6a.
# Entry: name | .app bundle | probe function | what to do.
_ONETIMESETUP_FIRSTRUN_APPS=(
    "Irvue|Irvue.app|_onetimesetup_probe_irvue|never launched: open it from Alfred, it walks you through the source and Launch at login"
    "Alfred 6|Alfred 6.app|_onetimesetup_probe_alfred_login|not a login item: Alfred 6 → General → tick Launch Alfred at login"
)

# Casks land in ~/Applications (HOMEBREW_CASK_OPTS), mas apps in /Applications.
# ONETIMESETUP_APP_DIRS (colon-separated) overrides both, for the tests.
_onetimesetup_app_installed() {
    local d dirs
    IFS=':' read -r -a dirs <<< "${ONETIMESETUP_APP_DIRS:-/Applications:$HOME/Applications}"
    for d in "${dirs[@]}"; do
        if [ -d "$d/$1" ]; then return 0; fi
    done
    return 1
}

# Login Items ("Open at Login" in System Settings), as "<name>\t<path>" lines;
# the path is empty when the app is gone. A test points
# ONETIMESETUP_LOGIN_ITEMS_FILE at a saved list. Live it asks System Events
# (sfltool dumpbtm hung on a second call, 2026-12-27).
_onetimesetup_login_items() {
    if [ -n "${ONETIMESETUP_LOGIN_ITEMS_FILE:-}" ]; then
        cat "$ONETIMESETUP_LOGIN_ITEMS_FILE"
        return 0
    fi
    osascript -e 'set out to ""' \
        -e 'tell application "System Events" to repeat with li in every login item' \
        -e 'set p to path of li' -e 'if p is missing value then set p to ""' \
        -e 'set out to out & (name of li) & tab & p & linefeed' \
        -e 'end repeat' -e 'return out' 2>/dev/null
}

_onetimesetup_probe_irvue() {
    # The app's own container (its Safari helper has a separate one).
    [ -d "$HOME/Library/Containers/com.leonspok.osx.Irvue" ]
}

_onetimesetup_probe_alfred_login() {
    printf '%s\n' "$_ONETIMESETUP_LOGIN_ITEMS" | grep -q '/Alfred 6\.app$'
}

lgreen_onetimesetup_macos_app_firstrun() {
    _onetimesetup_log "==> macOS apps that need their first run"

    local login_ok=1
    if ! _ONETIMESETUP_LOGIN_ITEMS=$(_onetimesetup_login_items); then
        login_ok=0
        _onetimesetup_log "  ⚠ Can't read Login Items (System Events); login checks skipped"
    fi
    local entry name app probe how all_ok=1
    for entry in "${_ONETIMESETUP_FIRSTRUN_APPS[@]}"; do
        IFS='|' read -r name app probe how <<< "$entry"
        if ! _onetimesetup_app_installed "$app"; then
            continue
        fi
        if [ $login_ok -eq 0 ] && [ "$probe" = "_onetimesetup_probe_alfred_login" ]; then
            all_ok=0
            continue
        fi
        if "$probe"; then
            _onetimesetup_log "  ✓ $name set up"
        else
            lgreen_onetimesetup_record_pending "$name" "$how"
            all_ok=0
        fi
    done

    # Login items left behind by an app that is gone (alfred@4 → alfred left
    # "Alfred 4" pointing at the removed Alfred 4.app).
    local item path
    while IFS=$'\t' read -r item path; do
        if [ -n "$item" ] && { [ -z "$path" ] || [ ! -e "$path" ]; }; then
            lgreen_onetimesetup_record_pending "Login item $item" \
                "its app is gone: System Settings → General → Login Items, remove it"
            all_ok=0
        fi
    done <<< "$_ONETIMESETUP_LOGIN_ITEMS"

    if [ $all_ok -eq 1 ]; then
        _onetimesetup_log "  ✓ Nothing waiting on a first run"
        lgreen_onetimesetup_record_task "macos_app_firstrun"
    fi
}

lgreen_onetimesetup_macos_tcc_reset() {
    _onetimesetup_log "==> macOS TCC Database Reset (Accessibility)"
    _onetimesetup_log ""
    _onetimesetup_log "  ⚠️  WARNING: This is DESTRUCTIVE!"
    _onetimesetup_log "  ⚠️  Resets ALL Accessibility permissions"
    _onetimesetup_log "  ⚠️  You must manually re-grant permissions afterward"
    _onetimesetup_log ""
    _onetimesetup_log "  This function is kept in DRY-RUN mode for safety."
    _onetimesetup_log "  To run manually:"
    _onetimesetup_log "    tccutil reset Accessibility"
    _onetimesetup_log ""

    # ALWAYS force dry-run for safety - this is too destructive
    _onetimesetup_log "  DRYRUN: Would run: tccutil reset Accessibility"
    _onetimesetup_log "  ⚠️  Manual execution required for safety"

    lgreen_onetimesetup_record_task "macos_tcc_reset_info_shown"
}

# =============================================================================
# Platform Hook (called by common infrastructure)
# =============================================================================

lgreen_onetimesetup_run_platform() {
    _onetimesetup_log "Platform detected: macOS (Darwin)"
    _onetimesetup_log ""

    lgreen_onetimesetup_macos_ssh_keychain
    lgreen_onetimesetup_macos_finder
    lgreen_onetimesetup_macos_tap_to_click_off
    lgreen_onetimesetup_macos_terminal
    lgreen_onetimesetup_macos_minimap_font
    lgreen_onetimesetup_macos_screenshot
    lgreen_onetimesetup_macos_capslock_control
    lgreen_onetimesetup_macos_spotlight_hotkey
    lgreen_onetimesetup_macos_spotlight_menubar
    lgreen_onetimesetup_macos_default_browser
    lgreen_onetimesetup_macos_app_firstrun

    # Note: TCC reset available as lgreen_onetimesetup_macos_tcc_reset
    # but not run automatically due to destructive nature
}

# Re-checks for pending items only (run_all calls this when no step changed).
lgreen_onetimesetup_run_platform_checks() {
    lgreen_onetimesetup_macos_app_firstrun
}
