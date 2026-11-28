#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_SCRIPT="$SCRIPT_DIR/flashdrive-sync.sh"

VENV_DIR="${FLASHDRIVE_SYNC_VENV:-$HOME/.local/share/flashdrive-sync/venv}"
BIN_DIR="${FLASHDRIVE_SYNC_BIN_DIR:-$HOME/.local/bin}"
TARGET_BIN="$BIN_DIR/flashdrive-sync"
SPOTDL_SPEC="${SPOTDL_SPEC:-spotdl>=4.6,<5}"

INSTALL_MODE="symlink"
DOWNLOAD_FFMPEG=0
SKIP_VENV=0

usage() {
  local exit_code="${1:-1}"
  cat >&2 <<EOF
Usage:
  ./install.sh [options]

Options:
      --venv <dir>        Virtualenv location (default: "$VENV_DIR")
      --bin-dir <dir>     Install directory for the executable (default: "$BIN_DIR")
      --copy              Copy flashdrive-sync.sh instead of creating a symlink
      --skip-venv         Skip creating virtualenv / installing spotdl (use spotdl from PATH)
      --download-ffmpeg   Run 'spotdl --download-ffmpeg' if ffmpeg is not installed
  -h, --help              Show this help message
EOF
  exit "$exit_code"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --venv)
      [ "$#" -ge 2 ] || usage 1
      VENV_DIR="$2"
      shift 2
      ;;
    --venv=*)
      VENV_DIR="${1#*=}"
      shift
      ;;
    --bin-dir)
      [ "$#" -ge 2 ] || usage 1
      BIN_DIR="$2"
      TARGET_BIN="$BIN_DIR/flashdrive-sync"
      shift 2
      ;;
    --bin-dir=*)
      BIN_DIR="${1#*=}"
      TARGET_BIN="$BIN_DIR/flashdrive-sync"
      shift
      ;;
    --copy)
      INSTALL_MODE="copy"
      shift
      ;;
    --skip-venv)
      SKIP_VENV=1
      shift
      ;;
    --download-ffmpeg)
      DOWNLOAD_FFMPEG=1
      shift
      ;;
    -h|--help)
      usage 0
      ;;
    *)
      echo "Error: unknown option '$1'." >&2
      usage 1
      ;;
  esac
done

[ -f "$SOURCE_SCRIPT" ] || {
  echo "Error: '$SOURCE_SCRIPT' not found." >&2
  exit 1
}

if ! command -v python3 >/dev/null 2>&1; then
  echo "Error: python3 is required. Install it first (e.g. 'sudo apt install python3 python3-venv')." >&2
  exit 1
fi

if [ "$SKIP_VENV" -eq 0 ]; then
  if [ ! -x "$VENV_DIR/bin/python" ]; then
    if ! python3 -m venv --help >/dev/null 2>&1; then
      echo "Error: python3 venv module is missing. On Ubuntu/Debian run: sudo apt install python3-venv" >&2
      exit 1
    fi
    echo "Creating virtualenv at '$VENV_DIR'..."
    mkdir -p "$(dirname "$VENV_DIR")"
    python3 -m venv "$VENV_DIR"
  fi

  echo "Installing '$SPOTDL_SPEC' in '$VENV_DIR'..."
  "$VENV_DIR/bin/pip" install --upgrade pip
  "$VENV_DIR/bin/pip" install --upgrade "$SPOTDL_SPEC"
fi

if ! command -v ffmpeg >/dev/null 2>&1 \
  && [ ! -x "$HOME/.config/spotdl/ffmpeg" ] \
  && [ ! -x "$HOME/.spotdl/ffmpeg" ]; then
  if [ "$DOWNLOAD_FFMPEG" -eq 1 ]; then
    if [ "$SKIP_VENV" -eq 0 ] && [ -x "$VENV_DIR/bin/spotdl" ]; then
      "$VENV_DIR/bin/spotdl" --download-ffmpeg
    elif command -v spotdl >/dev/null 2>&1; then
      spotdl --download-ffmpeg
    else
      echo "Warning: spotdl not found to download ffmpeg." >&2
    fi
  else
    echo "Note: ffmpeg was not found. Install it with 'sudo apt install ffmpeg' (or re-run with --download-ffmpeg)."
  fi
fi

chmod +x "$SOURCE_SCRIPT"
mkdir -p "$BIN_DIR"

if [ "$INSTALL_MODE" = "copy" ]; then
  cp "$SOURCE_SCRIPT" "$TARGET_BIN"
  chmod +x "$TARGET_BIN"
else
  ln -sfn "$SOURCE_SCRIPT" "$TARGET_BIN"
fi

echo "Installed '$TARGET_BIN' ($INSTALL_MODE -> '$SOURCE_SCRIPT')."

case ":$PATH:" in
  *":$BIN_DIR:"*)
    ;;
  *)
    echo "Note: '$BIN_DIR' is not in your PATH. Add this to your shell profile (~/.bashrc or ~/.zshrc):"
    echo "  export PATH=\"$BIN_DIR:\$PATH\""
    ;;
esac

echo "Done! Run 'flashdrive-sync --help' to get started."
