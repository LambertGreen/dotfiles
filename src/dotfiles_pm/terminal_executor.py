#!/usr/bin/env python3
"""
Terminal Executor Module

Handles spawning commands in terminal windows for interactive operations.
Designed to be extensible for future tmux integration.
"""

import os
import sys
import shlex
import subprocess
import shutil
import time
import json
from datetime import datetime
from abc import ABC, abstractmethod
from dataclasses import dataclass, asdict
from typing import Dict, Any, Optional, Tuple, List, Literal
from pathlib import Path


@dataclass
class TerminalSpawnResult:
    """
    Result of spawning a terminal with a command.

    Attributes:
        status: Whether spawn succeeded ('spawned') or failed ('failed')
        platform: Platform identifier (darwin, linux, wsl, windows, test)
        method: Terminal method used (Terminal.app, gnome-terminal, Windows Terminal, etc)
        command: Command that was spawned (truncated for display)
        error: Error message if status is 'failed'
        window_id: Platform-specific window identifier (macOS: AppleScript ID)
        title: Unique window title (Linux: for wmctrl)
        pid: Process ID (Linux: terminal process, used for fallback closure)
        log_file: Path to log file (when using tracked execution)
        status_file: Path to status file (when using tracked execution)
        operation: Operation name (when using tracked execution)
    """
    status: Literal['spawned', 'failed', 'completed']
    platform: str
    method: str
    command: str
    error: Optional[str] = None
    window_id: Optional[str] = None  # macOS: AppleScript window ID
    title: Optional[str] = None      # Linux: unique title for wmctrl
    pid: Optional[int] = None        # Linux: process ID for fallback
    log_file: Optional[str] = None   # Tracked execution
    status_file: Optional[str] = None # Tracked execution
    operation: Optional[str] = None  # Tracked execution
    exit_code: Optional[int] = None  # Test mode

    def to_dict(self) -> Dict[str, Any]:
        """Convert to dict for legacy compatibility"""
        return {k: v for k, v in asdict(self).items() if v is not None}

# Global registry to track spawned terminals
_spawned_terminals: List[Dict[str, Any]] = []

# How long a spawned terminal has to start run_tracked.sh before the operation
# counts as failed. Without it a terminal that never ran the wrapper is polled
# forever: on 2026-10-31 the mas upgrade line failed to parse in Terminal.app,
# no status file ever appeared, and `just upgrade` waited indefinitely.
SPAWN_START_TIMEOUT_SECS = 120

def _get_registry_file() -> Path:
    """Get the path to the terminal registry file"""
    return Path.home() / '.dotfiles' / 'logs' / 'terminal_registry.json'

def _load_terminal_registry() -> List[Dict[str, Any]]:
    """Load terminal registry from file"""
    registry_file = _get_registry_file()
    if registry_file.exists():
        try:
            return json.loads(registry_file.read_text())
        except Exception:
            return []
    return []

def _save_terminal_registry(terminals: List[Dict[str, Any]]) -> None:
    """Save terminal registry to file"""
    registry_file = _get_registry_file()
    registry_file.parent.mkdir(parents=True, exist_ok=True)
    registry_file.write_text(json.dumps(terminals, indent=2))


class TerminalExecutor(ABC):
    """Abstract base class for terminal executors"""

    @abstractmethod
    def spawn(self, command: str, title: Optional[str] = None) -> TerminalSpawnResult:
        """Spawn command in terminal"""
        pass

    @abstractmethod
    def can_close_terminals(self) -> bool:
        """
        Declare whether this executor can programmatically close spawned terminals.

        Returns:
            True if close_terminal() is supported, False otherwise
        """
        pass

    @abstractmethod
    def close_all_terminals(self) -> int:
        """
        Close all spawned terminals using platform-specific methods.

        Returns:
            Number of terminals successfully closed
        """
        pass

    def spawn_tracked(self, command: str, operation: str, auto_close: bool = False) -> TerminalSpawnResult:
        """
        Spawn command with logging and status tracking.

        Args:
            command: Command to execute
            operation: Name of operation (e.g., 'brew-upgrade')
            auto_close: Auto-close terminal on success

        Returns:
            Dict with status, log_file, and status_file paths
        """
        tracked_cmd, log_file, status_file = self.create_tracked_command(command, operation, auto_close)
        result = self.spawn(tracked_cmd, title=operation)

        # Enhance result with tracking info
        from dataclasses import replace
        tracked_result = replace(
            result,
            log_file=log_file,
            status_file=status_file,
            operation=operation
        )

        # Register terminal for tracking (with executor for in-memory registry)
        terminal_info = tracked_result.to_dict()
        terminal_info['executor'] = self

        # Add to both in-memory and persistent registry
        global _spawned_terminals
        _spawned_terminals.append(terminal_info)

        # Append to persistent registry (without executor - not serializable)
        current_registry = _load_terminal_registry()
        current_registry.append(tracked_result.to_dict())
        _save_terminal_registry(current_registry)

        return tracked_result

    def create_tracked_command(self, base_cmd: str, operation: str, auto_close: bool = False) -> Tuple[str, str, str]:
        """
        Create command with logging and status tracking using wrapper script.

        Args:
            base_cmd: Base command to execute
            operation: Operation name for file naming
            auto_close: Auto-close terminal on success

        Returns:
            Tuple of (tracked_command, log_file_path, status_file_path)
        """
        timestamp = datetime.now().strftime("%Y-%m-%d_%H%M%S")
        log_dir = Path.home() / '.dotfiles' / 'logs'
        log_dir.mkdir(parents=True, exist_ok=True)

        # Sanitize operation name for filename: replace spaces and special chars with hyphens
        import re
        safe_operation = re.sub(r'[^a-zA-Z0-9_-]+', '-', operation)
        safe_operation = re.sub(r'-+', '-', safe_operation).strip('-')  # Clean up multiple hyphens

        log_file = str(log_dir / f"{safe_operation}-{timestamp}.log")
        status_file = str(log_dir / f"{safe_operation}-{timestamp}.status")

        # Get the wrapper script path - try multiple locations
        wrapper_script = None

        # First try: DOTFILES_DIR environment variable
        if 'DOTFILES_DIR' in os.environ:
            wrapper_script = Path(os.environ['DOTFILES_DIR']) / 'scripts' / 'run_tracked.sh'

        # Second try: relative to this Python module
        if not wrapper_script or not wrapper_script.exists():
            wrapper_script = Path(__file__).parent.parent.parent / 'scripts' / 'run_tracked.sh'

        # Third try: ~/.dotfiles
        if not wrapper_script.exists():
            wrapper_script = Path.home() / '.dotfiles' / 'scripts' / 'run_tracked.sh'

        wrapper_script = str(wrapper_script)

        auto_close_arg = 'true' if auto_close else 'false'
        # shlex.quote, not "...": run_tracked.sh evals $COMMAND itself, so the
        # spawning shell must hand it over verbatim. Double quotes broke on any
        # command containing `"` -- the mas upgrade script left
        # `(before upgrade):` unquoted, zsh aborted the line with "no matches
        # found", and run_tracked.sh never ran (2026-10-31).
        args = ' '.join(shlex.quote(a) for a in (wrapper_script, operation, base_cmd, log_file, status_file))
        tracked_cmd = f'{args} {auto_close_arg}; exit'

        # run_tracked.sh overwrites this with "running" as soon as it starts, so
        # check_status can tell "slow" apart from "never started".
        Path(status_file).write_text(json.dumps(
            {'status': 'spawned', 'timestamp': int(time.time()), 'operation': operation}))

        return tracked_cmd, log_file, status_file

    def check_status(self, status_file: str) -> Dict[str, Any]:
        """
        Check the status of a tracked operation.

        Args:
            status_file: Path to status file

        Returns:
            Dict with status information or None if not found
        """
        try:
            status_path = Path(status_file)
            if status_path.exists():
                info = json.loads(status_path.read_text())
                if info.get('status') == 'spawned':
                    waited = time.time() - info.get('timestamp', 0)
                    if waited > SPAWN_START_TIMEOUT_SECS:
                        return {'status': 'error',
                                'error': f"{info.get('operation', 'command')} never started: "
                                         f"the terminal did not run run_tracked.sh within "
                                         f"{SPAWN_START_TIMEOUT_SECS}s (check the spawned window)"}
                    return {'status': 'running'}
                return info
            return {'status': 'running'}
        except Exception as e:
            return {'status': 'error', 'error': str(e)}

    def close_terminal(self, terminal_info: Dict[str, Any]) -> bool:
        """
        Close a spawned terminal.

        Args:
            terminal_info: Result from spawn() containing terminal details

        Returns:
            True if successfully closed, False otherwise
        """
        return False  # Default implementation does nothing

    def _in_tmux(self) -> bool:
        """Check if running inside tmux"""
        return os.environ.get('TMUX') is not None


class DarwinTerminalExecutor(TerminalExecutor):
    """macOS Terminal.app executor"""

    def can_close_terminals(self) -> bool:
        """Can close terminals via AppleScript"""
        return True

    def spawn(self, command: str, title: Optional[str] = None) -> TerminalSpawnResult:
        """Spawn command in Terminal.app using osascript"""
        try:
            # Escape for an AppleScript string literal: backslashes first, then quotes
            escaped_cmd = command.replace('\\', '\\\\').replace('"', '\\"')
            script = f'''
            tell application "Terminal"
                set newTab to do script "{escaped_cmd}"
                set newWindow to window 1 whose tabs contains newTab
                return id of newWindow
            end tell
            '''
            result = subprocess.run(['osascript', '-e', script], capture_output=True, text=True)

            # Extract window ID from AppleScript output
            window_id = None
            if result.returncode == 0 and result.stdout.strip():
                window_id = result.stdout.strip()

            return TerminalSpawnResult(
                status='spawned' if result.returncode == 0 else 'failed',
                platform='darwin',
                method='Terminal.app',
                command=command[:50] + '...' if len(command) > 50 else command,
                window_id=window_id
            )
        except Exception as e:
            return TerminalSpawnResult(
                status='failed',
                platform='darwin',
                method='Terminal.app',
                command=command[:50] + '...' if len(command) > 50 else command,
                error=str(e)
            )

    def close_terminal(self, terminal_info: Dict[str, Any]) -> bool:
        """Close Terminal.app window using AppleScript"""
        window_id = terminal_info.get('window_id')
        if not window_id or window_id == "same_window":
            return False

        try:
            script = f'''
            tell application "Terminal"
                close window id {window_id}
            end tell
            '''
            result = subprocess.run(['osascript', '-e', script], capture_output=True)
            return result.returncode == 0
        except Exception:
            return False

    def close_all_terminals(self) -> int:
        """Close all spawned Terminal.app windows by killing the app"""
        try:
            spawned_terminals = _load_terminal_registry()
            closed_count = len(spawned_terminals)
            # Kill Terminal.app — we only use it for spawned commands (user's terminal is Wezterm/etc)
            subprocess.run(['pkill', '-x', 'Terminal'], capture_output=True)
            return closed_count
        except Exception:
            return 0


class LinuxTerminalExecutor(TerminalExecutor):
    """Linux terminal executor with fallback chain"""

    def can_close_terminals(self) -> bool:
        """Can close terminals via wmctrl (if available)"""
        return shutil.which('wmctrl') is not None

    def close_terminal(self, terminal_info: Dict[str, Any]) -> bool:
        """
        Close a spawned Linux terminal window safely using its unique title.

        This is the SAFE way to close terminal windows:
        1. Use the unique title we set when spawning
        2. Use wmctrl to close only that specific window
        3. This prevents accidentally closing the terminal we're running from!

        Args:
            terminal_info: Result from spawn() containing terminal details including 'title'

        Returns:
            True if successfully closed, False otherwise
        """
        title = terminal_info.get('title')
        if not title:
            # Fallback: try PID-based cleanup (less safe)
            return self._close_terminal_by_pid(terminal_info)

        try:
            # Use wmctrl to close window by its unique title
            # This is safe because:
            # 1. The title is unique (includes PID and timestamp)
            # 2. Only our spawned windows have this title format
            # 3. Won't match the user's main terminal (Wezterm, etc.)
            result = subprocess.run(
                ['wmctrl', '-c', title],
                capture_output=True,
                stderr=subprocess.DEVNULL
            )

            # Wait a moment for the window to close
            time.sleep(0.3)

            # Verify the window is closed by checking if it's still in the window list
            check_result = subprocess.run(
                ['wmctrl', '-l'],
                capture_output=True,
                text=True
            )

            # If the title is no longer in the window list, it's closed
            is_closed = title not in check_result.stdout

            return is_closed

        except (FileNotFoundError, Exception):
            # wmctrl not available, fall back to PID-based cleanup
            return self._close_terminal_by_pid(terminal_info)

    def _close_terminal_by_pid(self, terminal_info: Dict[str, Any]) -> bool:
        """
        Fallback: Close terminal by killing its process tree.
        Less safe than title-based approach.
        """
        pid = terminal_info.get('pid')
        if not pid:
            return False

        try:
            # Kill all child processes
            subprocess.run(['pkill', '-P', str(pid)], stderr=subprocess.DEVNULL)
            time.sleep(0.2)

            # Kill parent
            try:
                os.kill(pid, 15)  # SIGTERM
                time.sleep(0.2)
                os.kill(pid, 9)  # SIGKILL
            except ProcessLookupError:
                pass

            return True
        except Exception:
            return False

    def spawn(self, command: str, title: Optional[str] = None) -> TerminalSpawnResult:
        """Try various Linux terminals in order of preference"""
        # Get user's shell from SHELL environment variable
        # IMPORTANT: Many users have .bashrc that auto-execs to zsh when interactive
        # So we detect and prefer zsh if available to avoid the exec loop
        user_shell = os.environ.get('SHELL', '/bin/bash')

        # If SHELL is bash, check if zsh is available (common in dotfiles setups)
        # This avoids the bash -> zsh exec that prevents commands from running
        if 'bash' in user_shell:
            zsh_path = shutil.which('zsh')
            if zsh_path:
                user_shell = zsh_path

        # Ensure we're using an absolute path
        if not user_shell.startswith('/'):
            user_shell = shutil.which(user_shell) or '/bin/bash'

        # Create a unique title for this terminal window so we can track and close it safely
        # Format: DOTFILES-PM-<operation>-<pid>-<timestamp>
        if not title:
            title = f"DOTFILES-PM-{os.getpid()}-{int(time.time())}"
        unique_title = f"DOTFILES-PM-{title}-{os.getpid()}-{int(time.time())}"

        # Build commands for different terminals
        # IMPORTANT: For commands to execute properly, we need to:
        # 1. Use the user's actual shell (from $SHELL environment variable)
        # 2. Set a unique title so we can identify and close this window later
        # 3. Tell the shell to execute the command with -c
        # 4. After command completes, exec the shell again to keep terminal open

        # For gnome-terminal (modern version 3.x+):
        # - Use '--title' to set a unique window title for tracking
        # - Use '--' followed by the command to execute
        # - The command after -- is executed directly (not parsed by gnome-terminal)
        # - We pass the user's shell with -c to run our command, then exec the shell to keep it open

        # Note: We use shell -c "command; exec shell" pattern to:
        # 1. Run the command
        # 2. After command completes, replace the process with an interactive shell (keeps terminal open)
        terminals = [
            ('gnome-terminal', ['gnome-terminal', '--title', unique_title, '--', user_shell, '-c', f'{command}; exec {user_shell}']),
            ('konsole', ['konsole', '-e', user_shell, '-c', f'{command}; exec {user_shell}']),
            ('xfce4-terminal', ['xfce4-terminal', '--title', unique_title, '-e', user_shell, '-c', f'{command}; exec {user_shell}']),
            ('xterm', ['xterm', '-T', unique_title, '-e', user_shell, '-c', f'{command}; exec {user_shell}'])
        ]

        for terminal_name, cmd in terminals:
            if shutil.which(terminal_name.split()[0]):
                try:
                    proc = subprocess.Popen(cmd)
                    return TerminalSpawnResult(
                        status='spawned',
                        platform='linux',
                        method=terminal_name,
                        command=command[:50] + '...' if len(command) > 50 else command,
                        pid=proc.pid,
                        title=unique_title  # Store title for safe cleanup
                    )
                except Exception:
                    continue

        # Fallback to blocking execution
        try:
            os.system(command)
            return TerminalSpawnResult(
                status='spawned',
                platform='linux',
                method='os.system (blocking)',
                command=command[:50] + '...' if len(command) > 50 else command
            )
        except Exception as e:
            return TerminalSpawnResult(
                status='failed',
                platform='linux',
                method='none',
                command=command[:50] + '...' if len(command) > 50 else command,
                error=str(e)
            )

    def close_all_terminals(self) -> int:
        """Close all DOTFILES-PM terminal windows using wmctrl"""
        try:
            # Find all DOTFILES-PM windows using wmctrl
            result = subprocess.run(
                ['wmctrl', '-l'],
                capture_output=True,
                text=True,
                check=False
            )

            if result.returncode != 0:
                # wmctrl not available, fall back to registry-based cleanup
                spawned_terminals = _load_terminal_registry()
                closed_count = 0
                for terminal_info in spawned_terminals:
                    if self.close_terminal(terminal_info):
                        closed_count += 1
                return closed_count

            # Use wmctrl to close all DOTFILES-PM windows
            lines = result.stdout.strip().split('\n')
            dotfiles_windows = [l for l in lines if 'DOTFILES-PM' in l and l.strip()]
            closed_count = 0

            for line in dotfiles_windows:
                window_id = line.split()[0]
                # Close window by ID
                close_result = subprocess.run(
                    ['wmctrl', '-ic', window_id],
                    capture_output=True,
                    check=False
                )
                if close_result.returncode == 0:
                    closed_count += 1

            return closed_count
        except Exception:
            return 0


class WSLTerminalExecutor(TerminalExecutor):
    """Windows Subsystem for Linux terminal executor"""

    def can_close_terminals(self) -> bool:
        """Cannot close Windows Terminal tabs from WSL"""
        return False

    def close_all_terminals(self) -> int:
        """Cannot close terminals from WSL"""
        return 0

    def spawn(self, command: str, title: Optional[str] = None) -> TerminalSpawnResult:
        """Spawn command in Windows Terminal from WSL"""
        try:
            # Get current working directory in WSL format
            cwd = os.getcwd()

            # Get WSL distro name
            distro_name = None
            try:
                with open('/etc/wsl.conf', 'r') as f:
                    for line in f:
                        if 'name' in line.lower():
                            distro_name = line.split('=')[1].strip()
                            break
            except:
                # Fallback: use WSL_DISTRO_NAME env var or hostname
                distro_name = os.environ.get('WSL_DISTRO_NAME') or os.uname().nodename

            # Try Windows Terminal first
            if shutil.which('wt.exe'):
                # Windows Terminal syntax for WSL:
                # wt.exe -w 0 nt --title "title" wsl.exe --cd /path bash
                # Then bash will start interactive shell and we source the command
                #
                # Alternative: Write command to temp script and execute that
                import tempfile
                import stat

                # Create temp script file
                fd, script_path = tempfile.mkstemp(suffix='.sh', prefix='dotfiles-pm-', text=True)
                try:
                    with os.fdopen(fd, 'w') as f:
                        f.write('#!/usr/bin/env bash\n')
                        f.write(command + '\n')
                        f.write('exec bash\n')  # Keep terminal open after command

                    # Make executable
                    os.chmod(script_path, stat.S_IRWXU)

                    wt_cmd = [
                        'wt.exe',
                        '-w', '0',  # Use new window in current terminal window group
                        'nt',       # New tab
                    ]

                    if title:
                        # Add DOTFILES-PM prefix for tracking
                        unique_title = f"DOTFILES-PM-{title}"
                        wt_cmd.extend(['--title', unique_title])

                    wt_cmd.extend([
                        'wsl.exe',
                        '--cd', cwd,  # Start in current directory
                        script_path
                    ])

                    subprocess.Popen(wt_cmd)
                    method = 'Windows Terminal'
                except Exception as e:
                    # Clean up on error
                    try:
                        os.unlink(script_path)
                    except:
                        pass
                    raise e
            else:
                # Fallback to cmd (less ideal but works)
                subprocess.Popen(['cmd.exe', '/c', 'start', 'wsl.exe', 'bash', '-c', command])
                method = 'cmd.exe'

            return TerminalSpawnResult(
                status='spawned',
                platform='wsl',
                method=method,
                command=command[:50] + '...' if len(command) > 50 else command
            )
        except Exception as e:
            return TerminalSpawnResult(
                status='failed',
                platform='wsl',
                method='none',
                command=command[:50] + '...' if len(command) > 50 else command,
                error=str(e)
            )


class WindowsTerminalExecutor(TerminalExecutor):
    """Native Windows terminal executor"""

    # MSYS2 root detection (cached)
    _msys2_root: Optional[str] = None

    def _get_msys2_root(self) -> Optional[str]:
        """Detect MSYS2 root directory."""
        if self._msys2_root:
            return self._msys2_root

        # Check environment variable first
        if env_root := os.environ.get('MSYS2_ROOT'):
            self._msys2_root = env_root.replace('\\', '/')
            return self._msys2_root

        # Check common locations
        for location in ['C:/msys64', 'C:/tools/msys64']:
            if Path(location.replace('/', '\\')).exists():
                self._msys2_root = location
                return self._msys2_root

        return None

    def _is_msys2_command(self, cmd: str) -> bool:
        """Check if command requires MSYS2 environment (e.g., pacman)."""
        msys2_indicators = [
            'pacman ',
            'pacman.exe',
            '/msys64/',
            '/msys2/',
        ]
        return any(indicator in cmd for indicator in msys2_indicators)

    def can_close_terminals(self) -> bool:
        """Cannot close Windows Terminal tabs programmatically yet"""
        return False

    def close_all_terminals(self) -> int:
        """Cannot close terminals on Windows yet"""
        return 0

    def create_tracked_command(self, base_cmd: str, operation: str, auto_close: bool = False) -> Tuple[str, str, str]:
        """
        Create command for Windows using PowerShell wrapper script.

        Overrides base class to use run_tracked.ps1 instead of run_tracked.sh
        """
        timestamp = datetime.now().strftime("%Y-%m-%d_%H%M%S")
        log_dir = Path.home() / '.dotfiles' / 'logs'
        log_dir.mkdir(parents=True, exist_ok=True)

        # Sanitize operation name for filename
        import re
        safe_operation = re.sub(r'[^a-zA-Z0-9_-]+', '-', operation)
        safe_operation = re.sub(r'-+', '-', safe_operation).strip('-')

        log_file = str(log_dir / f"{safe_operation}-{timestamp}.log")
        status_file = str(log_dir / f"{safe_operation}-{timestamp}.status")

        # Check if this is an MSYS2 command (e.g., pacman)
        is_msys2 = self._is_msys2_command(base_cmd)

        if is_msys2:
            # Use run_tracked.sh with MSYS2 bash
            wrapper_script = None

            # First try: DOTFILES_DIR environment variable
            if 'DOTFILES_DIR' in os.environ:
                wrapper_script = Path(os.environ['DOTFILES_DIR']) / 'scripts' / 'run_tracked.sh'

            # Second try: relative to this Python module
            if not wrapper_script or not wrapper_script.exists():
                wrapper_script = Path(__file__).parent.parent.parent / 'scripts' / 'run_tracked.sh'

            # Third try: ~/.dotfiles
            if not wrapper_script.exists():
                wrapper_script = Path.home() / '.dotfiles' / 'scripts' / 'run_tracked.sh'

            if not wrapper_script.exists():
                raise RuntimeError(f"Cannot find run_tracked.sh script. Searched: {wrapper_script}")

            # Convert paths to forward slashes for MSYS2
            wrapper_script_path = str(wrapper_script).replace('\\', '/')
            log_file_path = log_file.replace('\\', '/')
            status_file_path = status_file.replace('\\', '/')
            auto_close_arg = 'true' if auto_close else 'false'

            # Return tuple with 'msys2' marker: (shell_type, wrapper_script, operation, command, log_file, status_file, auto_close)
            return ('msys2', wrapper_script_path, operation, base_cmd, log_file_path, status_file_path, auto_close_arg), log_file, status_file

        else:
            # Use run_tracked.ps1 with PowerShell (existing behavior)
            wrapper_script = None

            # First try: DOTFILES_DIR environment variable
            if 'DOTFILES_DIR' in os.environ:
                wrapper_script = Path(os.environ['DOTFILES_DIR']) / 'scripts' / 'run_tracked.ps1'

            # Second try: relative to this Python module
            if not wrapper_script or not wrapper_script.exists():
                wrapper_script = Path(__file__).parent.parent.parent / 'scripts' / 'run_tracked.ps1'

            # Third try: ~/.dotfiles
            if not wrapper_script.exists():
                wrapper_script = Path.home() / '.dotfiles' / 'scripts' / 'run_tracked.ps1'

            if not wrapper_script.exists():
                raise RuntimeError(f"Cannot find run_tracked.ps1 script. Searched: {wrapper_script}")

            # Convert paths to forward slashes (works in MSYS2 Python subprocess)
            wrapper_script_win = str(wrapper_script).replace('\\', '/')
            log_file_win = log_file.replace('\\', '/')
            status_file_win = status_file.replace('\\', '/')
            auto_close_arg = 'true' if auto_close else 'false'

            # Return tuple: (shell_type, wrapper_script, operation, command, log_file, status_file, auto_close)
            return ('powershell', wrapper_script_win, operation, base_cmd, log_file_win, status_file_win, auto_close_arg), log_file, status_file

    def _get_clean_windows_environment(self) -> dict:
        """
        Get a clean Windows environment without MSYS2 Unix-path corruption.

        When running from MSYS2 Python, subprocess.Popen() inherits Unix-style PATH
        (/c/Program Files/...) which causes PowerShell command resolution to break.
        This method builds a clean Windows environment from registry values.
        """
        try:
            # Get System PATH from Windows registry
            result = subprocess.run(
                ['powershell.exe', '-NoProfile', '-Command',
                 "[System.Environment]::GetEnvironmentVariable('Path', 'Machine')"],
                capture_output=True, text=True, check=True
            )
            system_path = result.stdout.strip()

            # Get User PATH from Windows registry
            result = subprocess.run(
                ['powershell.exe', '-NoProfile', '-Command',
                 "[System.Environment]::GetEnvironmentVariable('Path', 'User')"],
                capture_output=True, text=True, check=True
            )
            user_path = result.stdout.strip()

            # Combine System + User PATH (Windows convention)
            clean_path = f"{system_path};{user_path}" if user_path else system_path

            # Build minimal clean environment
            # Copy critical Windows environment variables
            clean_env = {
                'PATH': clean_path,
                'SYSTEMROOT': os.environ.get('SYSTEMROOT', 'C:\\Windows'),
                'TEMP': os.environ.get('TEMP', 'C:\\Windows\\Temp'),
                'TMP': os.environ.get('TMP', 'C:\\Windows\\Temp'),
                'USERPROFILE': os.environ.get('USERPROFILE', os.path.expanduser('~')),
                'HOMEDRIVE': os.environ.get('HOMEDRIVE', 'C:'),
                'HOMEPATH': os.environ.get('HOMEPATH', '\\Users\\' + os.environ.get('USERNAME', '')),
                'USERNAME': os.environ.get('USERNAME', ''),
                'COMPUTERNAME': os.environ.get('COMPUTERNAME', ''),
                'USERDOMAIN': os.environ.get('USERDOMAIN', ''),
            }

            return clean_env

        except Exception as e:
            # Fallback: use current environment (will have MSYS2 corruption)
            print(f"Warning: Failed to build clean Windows environment: {e}")
            print("Falling back to inherited environment (may have PATH issues)")
            return None

    def spawn(self, command: str, title: Optional[str] = None) -> TerminalSpawnResult:
        """
        Spawn command in Windows Terminal using PowerShell.

        Uses batch file intermediary to break MSYS2 environment pollution:
        - MSYS2 Python → spawn_wt_clean.bat → wt.exe → pwsh.exe
        - Batch file reads clean Windows environment from registry
        - Avoids PATH corruption and MSYSTEM pollution
        """
        try:
            # Find batch file launcher
            batch_locations = [
                Path(__file__).parent.parent.parent / 'scripts' / 'spawn_wt_clean.bat',
                Path.home() / '.dotfiles' / 'scripts' / 'spawn_wt_clean.bat',
            ]

            batch_file = None
            for loc in batch_locations:
                if loc.exists():
                    batch_file = str(loc).replace('\\', '/')
                    break

            if not batch_file:
                raise RuntimeError("Batch file launcher (spawn_wt_clean.bat) not found")

            # Build title
            tab_title = f'DOTFILES-PM-{title}' if title else 'DOTFILES-PM'

            # Build batch file arguments
            if isinstance(command, tuple):
                # Check shell type (first element)
                shell_type = command[0] if len(command) > 0 else 'powershell'

                if shell_type == 'msys2':
                    # MSYS2 command: use bash.exe with run_tracked.sh
                    # Tuple: ('msys2', wrapper_script, operation, base_cmd, log_file, status_file, auto_close)
                    _, wrapper_script, operation, base_cmd, log_file, status_file, auto_close = command

                    msys2_root = self._get_msys2_root()
                    if not msys2_root:
                        raise RuntimeError("MSYS2 not found - required for pacman commands")

                    bash_exe = f'{msys2_root}/usr/bin/bash.exe'

                    # Write command to temp shell script
                    import tempfile
                    fd, temp_script = tempfile.mkstemp(suffix='.sh', prefix='dotfiles-pm-', dir=os.environ.get('TEMP'), text=True)
                    with os.fdopen(fd, 'w', newline='\n') as f:  # Use Unix line endings
                        f.write('#!/usr/bin/env bash\n')
                        f.write(f'{wrapper_script} "{operation}" "{base_cmd}" "{log_file}" "{status_file}" {auto_close}\n')

                    # Convert to forward slashes for MSYS2
                    temp_script_path = temp_script.replace('\\', '/')

                    # Create a wrapper batch file to call bash
                    # Note: bash no longer auto-execs to zsh by default (opt-in via DOTFILES_BASH_EXEC_ZSH)
                    fd2, temp_batch = tempfile.mkstemp(suffix='.bat', prefix='dotfiles-pm-', dir=os.environ.get('TEMP'), text=True)
                    with os.fdopen(fd2, 'w') as f:
                        f.write('@echo off\n')
                        f.write(f'"{bash_exe}" -l "{temp_script_path}"\n')

                    temp_batch_path = temp_batch.replace('\\', '/')

                    # Use cmd.exe to run our wrapper batch file
                    batch_args = [
                        batch_file,
                        tab_title,
                        'cmd.exe',
                        '/c',
                        temp_batch_path
                    ]
                elif shell_type == 'powershell':
                    # PowerShell command (existing behavior)
                    # Tuple: ('powershell', script_path, operation, base_cmd, log_file, status_file, auto_close)
                    _, script_path, operation, base_cmd, log_file, status_file, auto_close = command
                    batch_args = [
                        batch_file,
                        tab_title,
                        'pwsh.exe',
                        '-NoProfile',  # Skip user profile to avoid module import errors
                        '-NoExit',
                        '-File', script_path,
                        '-Operation', operation,
                        '-Command', base_cmd,
                        '-LogFile', log_file,
                        '-StatusFile', status_file,
                        '-AutoClose', auto_close
                    ]
                else:
                    # Legacy tuple format (backwards compatibility)
                    script_path, operation, base_cmd, log_file, status_file, auto_close = command
                    batch_args = [
                        batch_file,
                        tab_title,
                        'pwsh.exe',
                        '-NoProfile',
                        '-NoExit',
                        '-File', script_path,
                        '-Operation', operation,
                        '-Command', base_cmd,
                        '-LogFile', log_file,
                        '-StatusFile', status_file,
                        '-AutoClose', auto_close
                    ]
            else:
                # Legacy: command string
                batch_args = [
                    batch_file,
                    tab_title,
                    'pwsh.exe',
                    '-NoProfile',  # Skip user profile to avoid module import errors
                    '-NoExit',
                    '-Command', command
                ]

            # Spawn via batch file (breaks MSYS2 environment chain)
            subprocess.Popen(batch_args)

            # Format command for display
            cmd_display = str(command) if isinstance(command, tuple) else command
            cmd_display = cmd_display[:50] + '...' if len(cmd_display) > 50 else cmd_display

            return TerminalSpawnResult(
                status='spawned',
                platform='windows',
                method='Windows Terminal (batch)',
                command=cmd_display
            )
        except Exception as e:
            # Format command for display
            cmd_display = str(command) if isinstance(command, tuple) else command
            cmd_display = cmd_display[:50] + '...' if len(cmd_display) > 50 else cmd_display

            return TerminalSpawnResult(
                status='failed',
                platform='windows',
                method='none',
                command=cmd_display,
                error=str(e)
            )


class TmuxTerminalExecutor(TerminalExecutor):
    """Tmux-based terminal executor (future enhancement)"""

    def can_close_terminals(self) -> bool:
        """Delegate to system executor for now"""
        executor = create_terminal_executor(force_system=True)
        return executor.can_close_terminals()

    def close_all_terminals(self) -> int:
        """Delegate to system executor for now"""
        executor = create_terminal_executor(force_system=True)
        return executor.close_all_terminals()

    def spawn(self, command: str, title: Optional[str] = None) -> TerminalSpawnResult:
        """
        Spawn command in tmux window or pane

        TODO: Implement in Phase 2
        - New window vs split-pane decision
        - Session management
        - Status tracking
        """
        # For now, delegate to platform executor
        executor = create_terminal_executor(force_system=True)
        return executor.spawn(command, title)


def detect_platform() -> str:
    """Detect the current platform"""
    if sys.platform == 'darwin':
        return 'darwin'
    elif sys.platform == 'win32':
        return 'windows'
    elif sys.platform in ('cygwin', 'msys'):
        # MSYS2/Cygwin Python on Windows
        return 'windows'
    elif sys.platform.startswith('linux'):
        # Check for WSL
        if 'microsoft' in os.uname().release.lower():
            return 'wsl'
        return 'linux'
    else:
        return 'unknown'


def create_terminal_executor(force_system: bool = False) -> TerminalExecutor:
    """
    Factory function to create appropriate terminal executor.

    Args:
        force_system: Force system terminal even if in tmux

    Returns:
        Platform-appropriate TerminalExecutor instance
    """
    # Check for tmux first (unless forced to use system)
    if not force_system and os.environ.get('TMUX'):
        return TmuxTerminalExecutor()

    platform = detect_platform()

    # Over ssh with no tmux, the Darwin executor's osascript asks Terminal.app
    # to open a window on a GUI session ssh can't reach: nothing opens, status
    # stays "spawned", no log, and the caller waits forever. Fail loudly.
    # Seen setting up a fresh Mac remotely (`just install` over ssh, 2026-12).
    # TODO: the tmux route over ssh also hung the same way; not yet diagnosed.
    # (Reaching here means no tmux, or force_system: Terminal.app either way.)
    if platform == 'darwin' and os.environ.get('SSH_CONNECTION'):
        raise RuntimeError(
            "Over ssh without tmux, dotfiles_pm can't open a Terminal.app window on macOS. "
            "Run this from a terminal on the Mac itself."
        )

    executors = {
        'darwin': DarwinTerminalExecutor,
        'linux': LinuxTerminalExecutor,
        'wsl': WSLTerminalExecutor,
        'windows': WindowsTerminalExecutor
    }

    if platform not in executors:
        raise RuntimeError(f"Unsupported platform: {platform} (sys.platform={sys.platform}). Cannot create terminal executor.")

    executor_class = executors[platform]
    return executor_class()


# Convenience functions
def spawn_in_terminal(command: str, title: Optional[str] = None) -> TerminalSpawnResult:
    """
    Convenience function to spawn command in terminal.

    Args:
        command: Command to execute
        title: Optional title for the terminal

    Returns:
        TerminalSpawnResult with execution status
    """
    executor = create_terminal_executor()
    return executor.spawn(command, title)


def get_spawned_terminals() -> List[Dict[str, Any]]:
    """Get list of all spawned terminals"""
    return _load_terminal_registry()


def close_all_terminals() -> int:
    """
    Close all spawned terminals using platform-specific methods.

    Returns:
        Number of terminals successfully closed
    """
    executor = create_terminal_executor()
    closed_count = executor.close_all_terminals()

    # Clear registries regardless
    global _spawned_terminals
    _spawned_terminals.clear()
    _save_terminal_registry([])

    return closed_count


def prompt_close_terminals() -> None:
    """
    Prompt user to close spawned terminals with auto-close timeout.

    By default, terminals will auto-close after a timeout (configurable via
    DOTFILES_TERMINAL_CLOSE_TIMEOUT env var, default 10 seconds).
    User can press ESC to cancel auto-close and keep terminals open.
    """
    # Check if current executor can close terminals
    executor = create_terminal_executor()
    can_close = executor.can_close_terminals()

    # Count actual DOTFILES-PM windows instead of using registry
    try:
        result = subprocess.run(['wmctrl', '-l'], capture_output=True, text=True, check=False)
        dotfiles_windows = [l for l in result.stdout.split('\n') if 'DOTFILES-PM' in l and l.strip()]
        num_terminals = len(dotfiles_windows)
    except Exception:
        # Fallback to registry count
        spawned_terminals = _load_terminal_registry()
        num_terminals = len(spawned_terminals)

    if num_terminals == 0:
        return

    print(f"\n🖥️  {num_terminals} terminal(s) were opened during this session")

    # Be honest about capabilities
    if not can_close:
        print(f"ℹ️  Please close terminals manually when done (auto-close not supported on this platform)")
        return

    # Get timeout from environment variable (default 60 seconds)
    timeout = int(os.environ.get('DOTFILES_TERMINAL_CLOSE_TIMEOUT', '60'))

    print(f"⏱️  Auto-closing in {timeout} seconds... (press ESC to cancel)")

    import select
    import sys
    import termios
    import tty

    # Save terminal settings
    old_settings = None
    try:
        old_settings = termios.tcgetattr(sys.stdin)
        tty.setcbreak(sys.stdin.fileno())

        start_time = time.time()
        cancelled = False

        while time.time() - start_time < timeout:
            remaining = int(timeout - (time.time() - start_time))
            # Update countdown
            print(f"\r⏱️  Closing in {remaining} seconds... (ENTER=close now, ESC=cancel)  ", end='', flush=True)

            # Check for input (non-blocking)
            if select.select([sys.stdin], [], [], 0.1)[0]:
                char = sys.stdin.read(1)
                # Enter is '\n' or '\r' - close immediately
                if char in ('\n', '\r'):
                    print(f"\n🗑️  Closing {num_terminals} terminal(s)...")
                    closed = close_all_terminals()
                    print(f"✅ Closed {closed} terminal(s)")
                    return
                # ESC key is '\x1b' - cancel countdown and keep open
                elif char == '\x1b':
                    cancelled = True
                    print(f"\n📋 Auto-close cancelled - terminals left open for review")
                    break

            time.sleep(0.1)

        if not cancelled:
            print(f"\n🗑️  Closing {num_terminals} terminal(s)...")
            closed = close_all_terminals()
            print(f"✅ Closed {closed} terminal(s)")
        else:
            # User cancelled - now wait for Enter to close on their timeline
            # Restore normal terminal mode for input
            termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_settings)
            try:
                input(f"📌 Press ENTER when ready to close terminals (or Ctrl+C to leave open): ")
                print(f"🗑️  Closing {num_terminals} terminal(s)...")
                closed = close_all_terminals()
                print(f"✅ Closed {closed} terminal(s)")
            except KeyboardInterrupt:
                print(f"\n📋 Terminals left open for review")

    except (termios.error, IOError, OSError):
        # Terminal doesn't support raw mode (e.g., non-interactive, CI, Claude Code)
        # Fall back to immediate close
        print(f"\n🗑️  Closing {num_terminals} terminal(s)...")
        closed = close_all_terminals()
        print(f"✅ Closed {closed} terminal(s)")
    except KeyboardInterrupt:
        print(f"\n📋 Interrupted - terminals left open for review")
    finally:
        # Restore terminal settings
        if old_settings:
            try:
                termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_settings)
            except:
                pass


def spawn_tracked(command: str, operation: str, auto_close: bool = False, test_mode: bool = False) -> TerminalSpawnResult:
    """
    Spawn command with logging and status tracking.

    Args:
        command: Command to execute
        operation: Name of operation (e.g., 'brew-upgrade')
        auto_close: Auto-close terminal on success
        test_mode: Run locally for testing instead of spawning terminal

    Returns:
        TerminalSpawnResult with status, log_file, and status_file paths
    """
    if test_mode or os.environ.get('DOTFILES_TEST_MODE') == 'true':
        # Run locally for testing
        import tempfile
        import subprocess

        with tempfile.TemporaryDirectory() as tmpdir:
            log_file = f"{tmpdir}/{operation}.log"
            status_file = f"{tmpdir}/{operation}.status"

            print(f"TEST MODE: Running {operation} locally")
            proc = subprocess.run(
                command,
                shell=True,
                capture_output=True,
                text=True,
                timeout=10
            )

            # Write results
            with open(log_file, 'w') as f:
                f.write(proc.stdout)
                f.write(proc.stderr)

            with open(status_file, 'w') as f:
                import json
                json.dump({
                    'status': 'completed',
                    'exit_code': proc.returncode,
                    'test_mode': True
                }, f)

            return TerminalSpawnResult(
                status='completed',
                platform='test',
                method='local',
                command=command[:50] + '...' if len(command) > 50 else command,
                log_file=log_file,
                status_file=status_file,
                operation=operation,
                exit_code=proc.returncode
            )

    executor = create_terminal_executor()
    return executor.spawn_tracked(command, operation, auto_close)
