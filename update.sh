#!/usr/bin/env bash
set -euo pipefail

CONFIG_DIR="$(cd "$(dirname "$0")" && pwd)"
HOST="${1:-}"

# Never let root write to the repo's .git or flake.lock when this script is
# invoked via sudo/sudo-env.  Mirrors rebuild.sh's owner detection.
if [ "$(id -u)" -eq 0 ]; then
  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
    REPO_USER="$SUDO_USER"
  else
    REPO_USER="$(stat -c %U "$CONFIG_DIR" 2>/dev/null || true)"
  fi
  if [ -z "$REPO_USER" ] || [ "$REPO_USER" = root ]; then
    echo "Refusing to run as root: could not determine the repo owner." >&2
    exit 1
  fi
  as_user() { sudo -u "$REPO_USER" -- "$@"; }
else
  as_user() { "$@"; }
fi

cd "$CONFIG_DIR" || { echo "Error: Could not navigate to $CONFIG_DIR"; exit 1; }

echo "Pulling latest changes..."
as_user git pull --ff-only || echo "Warning: git pull failed, continuing with local changes..."

echo "Updating flake inputs..."
as_user nix flake update

echo "Rebuilding..."
exec ./rebuild.sh "$HOST"
