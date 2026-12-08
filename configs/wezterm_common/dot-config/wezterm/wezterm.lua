local wezterm = require('wezterm')

-- Color schemes
local light_theme = 'OneHalfLight'
local dark_theme = 'OneHalfDark'

-- Disabled: follow OS appearance. Preferred behavior but causes mismatch with
-- internal shells that cannot dynamically switch (see docs/THEME_STRATEGY.org).
-- Uncomment to re-enable if shell theme propagation is solved.
-- local function scheme_for_appearance(appearance)
--   if appearance:find('Dark') then
--     return dark_theme
--   else
--     return light_theme
--   end
-- end

-- Allow working with both the current release and the nightly
local config = {}
if wezterm.config_builder then
  config = wezterm.config_builder()
end

-- Set font with fallback for symbols
-- TODO: Use `Aporetic` font for `Windows` and `Linux`
if wezterm.target_triple:find('windows') then
  config.font = wezterm.font_with_fallback({
    "Iosevka NFM",
    "Symbols Nerd Font Mono"
  })
  config.font_size = 10
  config.window_background_opacity = 0.95
  -- Add the default program configuration here
  config.default_prog = {
    'cmd.exe',
    '/K',
    '%USERPROFILE%\\WindowsCommand\\dev.cmd'
  }
  -- Set initial window dimensions
  config.initial_rows = 35
  config.initial_cols = 120
elseif wezterm.target_triple:find('apple') then
  config.font = wezterm.font_with_fallback({
    "Aporetic Sans Mono",
    "Symbols Nerd Font Mono"
  })
  config.font_size = 13
  config.window_background_opacity = 0.95
  config.macos_window_background_blur = 20
  config.window_decorations = 'INTEGRATED_BUTTONS | RESIZE | MACOS_FORCE_ENABLE_SHADOW'
  config.default_prog = { 'zsh', '-l' }
else
  -- Linux: explicitly use zsh as login shell
  config.default_prog = { 'zsh', '-l' }
end

-- macOS/Linux: keychain owns the ssh-agent. WezTerm's default agent points
-- SSH_AUTH_SOCK at a symlink (~/.local/share/wezterm/agent.<pid>) that
-- keychain >= 3 rejects ("rejected socket (symlink)") and then spawns its own
-- agent anyway. No unix/ssh mux domains are used, so the symlink buys nothing.
-- Windows keeps the default: there it proxies the OpenSSH named pipe (untested).
if not wezterm.target_triple:find('windows') then
  config.mux_enable_ssh_agent = false
end

-- Tab bar: always show fancy tab bar so WezTerm draws its own dark title area
-- (native macOS title bar follows system appearance and can't be forced dark)
config.use_fancy_tab_bar = true
config.show_new_tab_button_in_tab_bar = false
config.hide_tab_bar_if_only_one_tab = false
config.window_frame = {
  active_titlebar_bg = '#282c34',
  inactive_titlebar_bg = '#282c34',
  font = wezterm.font({ family = 'Aporetic Sans Mono', weight = 'Bold' }),
  font_size = 12.0,
}

-- Background transparency (Windows-specific; macOS handled in platform block above)
if wezterm.target_triple:find('windows') then
  config.window_background_opacity = 0.95
-- TODO: This option is still pretty new, and hence one should check for
-- existence before use
-- config.win32_system_backdrop = 'Acrylic'
end

-- Color Scheme: hardcode dark. See docs/THEME_STRATEGY.org for rationale.
-- Disabled: follow OS appearance. Uncomment to re-enable.
-- local appearance = wezterm.gui.get_appearance()
-- config.color_scheme = scheme_for_appearance(appearance)
-- local theme_mode = appearance:find('Dark') and 'dark' or 'light'
config.color_scheme = dark_theme
config.set_environment_variables = {
  LGREEN_SHELL_THEME_MODE = 'dark',
}


-- Function to toggle the theme
local function ToggleTheme(window, _)
  local current_mode = window:effective_config().color_scheme
  local overrides = window:get_config_overrides() or {}

  if current_mode == light_theme then
    overrides.color_scheme = dark_theme
  else
    overrides.color_scheme = light_theme
  end

  window:set_config_overrides(overrides)
  wezterm.log_info('Switched to: ' .. overrides.color_scheme)
end

-- Keybindings
config.enable_csi_u_key_encoding = true
config.leader = { key = 'a', mods = 'ALT', timeout_milliseconds = 2000 }
config.keys = {
   -- Use super key based copy/paste
   { key = 'c', mods = 'SUPER', action = wezterm.action.CopyTo('Clipboard') },
   { key = 'v', mods = 'SUPER', action = wezterm.action.PasteFrom('Clipboard') },

   -- Enter copy mode with Leader+]
   { key = '[', mods = 'LEADER', action = wezterm.action.ActivateCopyMode },

  -- Full screen and theme toggle
  { key = 'f', mods = 'LEADER', action = 'ToggleFullScreen' },
  { key = 't', mods = 'LEADER', action = wezterm.action_callback(ToggleTheme) },

  -- Splits
  {
    key = '"',
    mods = 'LEADER',
    action = wezterm.action({
      SplitVertical = { domain = 'CurrentPaneDomain' },
    }),
  },
  {
    key = '%',
    mods = 'LEADER',
    action = wezterm.action({
      SplitHorizontal = { domain = 'CurrentPaneDomain' },
    }),
  },

  -- Pane controls and navigation
  { key = 'z', mods = 'LEADER', action = 'TogglePaneZoomState' },
  {
    key = 'o',
    mods = 'LEADER',
    action = wezterm.action({ ActivatePaneDirection = 'Next' }),
  },
  {
    key = 'h',
    mods = 'LEADER',
    action = wezterm.action({ ActivatePaneDirection = 'Left' }),
  },
  {
    key = 'j',
    mods = 'LEADER',
    action = wezterm.action({ ActivatePaneDirection = 'Down' }),
  },
  {
    key = 'k',
    mods = 'LEADER',
    action = wezterm.action({ ActivatePaneDirection = 'Up' }),
  },
  {
    key = 'l',
    mods = 'LEADER',
    action = wezterm.action({ ActivatePaneDirection = 'Right' }),
  },

  -- Pane resizing
  {
    key = 'H',
    mods = 'LEADER',
    action = wezterm.action({ AdjustPaneSize = { 'Left', 5 } }),
  },
  {
    key = 'J',
    mods = 'LEADER',
    action = wezterm.action({ AdjustPaneSize = { 'Down', 5 } }),
  },
  {
    key = 'K',
    mods = 'LEADER',
    action = wezterm.action({ AdjustPaneSize = { 'Up', 5 } }),
  },
  {
    key = 'L',
    mods = 'LEADER',
    action = wezterm.action({ AdjustPaneSize = { 'Right', 5 } }),
  },

  -- Tabs management
  {
    key = 'c',
    mods = 'LEADER',
    action = wezterm.action({ SpawnTab = 'CurrentPaneDomain' }),
  },
  {
    key = 'p',
    mods = 'LEADER',
    action = wezterm.action({ ActivateTabRelative = -1 }),
  },
  {
    key = 'n',
    mods = 'LEADER',
    action = wezterm.action({ ActivateTabRelative = 1 }),
  },

  -- Close actions
  {
    key = '&',
    mods = 'LEADER',
    action = wezterm.action({ CloseCurrentTab = { confirm = true } }),
  },
  {
    key = 'x',
    mods = 'LEADER',
    action = wezterm.action({ CloseCurrentPane = { confirm = true } }),
  },

  -- Config from Claude Code Wezterm setup integration
  {
    key="Enter",
    mods="SHIFT",
    action=wezterm.action{SendString="\x1b\r"}},
}

-- Launch Menu (access with Ctrl+Shift+L by default)
-- TODO: Create a Keypirinha plugin (similar to keypirinha-terminal-profiles) that reads
-- WezTerm's launch_menu configuration and provides direct launch shortcuts in Keypirinha.
-- This would enable launching specific shell+terminal combinations via Keypirinha launcher.
if wezterm.target_triple:find('windows') then
  config.launch_menu = {
    {
      label = 'MSYS2 UCRT64',
      args = { 'C:\\msys64\\msys2_shell.cmd', '-defterm', '-here', '-no-start', '-ucrt64' },
    },
    {
      label = 'MSYS2 MINGW64',
      args = { 'C:\\msys64\\msys2_shell.cmd', '-defterm', '-here', '-no-start', '-mingw64' },
    },
    {
      label = 'MSYS2 MSYS',
      args = { 'C:\\msys64\\msys2_shell.cmd', '-defterm', '-here', '-no-start', '-msys2' },
    },
    {
      label = 'PowerShell',
      args = { 'pwsh.exe' },
    },
    {
      label = 'CMD with Clink',
      args = { 'cmd.exe', '/K', '%USERPROFILE%\\WindowsCommand\\dev.cmd' },
    },
    {
      label = 'WSL',
      args = { 'wsl.exe', '~' },
    },
  }
end

return config
