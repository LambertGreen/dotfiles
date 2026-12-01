#!/usr/bin/env bash
set -euo pipefail

echo "🐍 Installing Python 3 on macOS..."

# dotfiles_pm needs Python >= 3.10 (PEP 604 `X | None` hints). A bare Mac's
# python3 is the Xcode CLT 3.9 stub, so "python3 exists" is not enough.
python3_ok() {
    command -v python3 >/dev/null 2>&1 &&
        python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null
}

if python3_ok; then
    echo "✅ Python 3 is already installed: $(python3 --version)"
    exit 0
fi
if command -v python3 >/dev/null 2>&1; then
    echo "⚠️  $(command -v python3) is $(python3 --version 2>&1); need >= 3.10, installing Homebrew python"
fi

# Check if Homebrew is installed
if ! command -v brew >/dev/null 2>&1; then
    echo "❌ Homebrew is not installed. Install it first."
    exit 1
fi

# Install Python 3 via Homebrew
echo "📦 Installing Python 3 via Homebrew..."
brew install python3

# Verify installation (brew's python3 must win on PATH)
hash -r
if python3_ok; then
    echo "✅ Python 3 installed successfully: $(python3 --version)"
else
    echo "❌ Failed to install Python 3"
    exit 1
fi
