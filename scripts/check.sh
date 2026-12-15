#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -gt 1 ]; then
  echo "usage: $0 [--all|nixos-host]" >&2
  exit 2
fi

if [ "${1:-}" = "--all" ]; then
  HOST=""
elif [ -n "${1:-}" ]; then
  HOST="$1"
else
  HOST="$(hostname)"
fi

CONFIG_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$CONFIG_DIR"

export PATH="/run/wrappers/bin:/nix/var/nix/profiles/default/bin:/run/current-system/sw/bin:$PATH"
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0=safe.directory
export GIT_CONFIG_VALUE_0="$CONFIG_DIR"

if [ ! -d .git ]; then
  echo "error: $CONFIG_DIR is not a git checkout" >&2
  exit 1
fi

echo "==> Nix formatting (alejandra --check)"
if ! command -v alejandra >/dev/null 2>&1; then
  echo "error: alejandra is required for the repository checks" >&2
  exit 1
fi
mapfile -t nix_files < <(git ls-files --cached --others --exclude-standard '*.nix')
if [ "${#nix_files[@]}" -gt 0 ]; then
  alejandra --check "${nix_files[@]}"
fi

echo "==> Shell syntax (bash -n)"
mapfile -t shell_files < <(git ls-files --cached --others --exclude-standard '*.sh')
for file in "${shell_files[@]}"; do
  bash -n "$file"
done

echo "==> Shell lint (shellcheck)"
if ! command -v shellcheck >/dev/null 2>&1; then
  echo "error: shellcheck is required for the repository checks" >&2
  exit 1
fi
if [ "${#shell_files[@]}" -gt 0 ]; then
  shellcheck -S warning "${shell_files[@]}"
fi

if [ -n "$HOST" ]; then
  echo "==> Flake evaluation (nixosConfigurations.$HOST)"
  nix eval --impure --raw "$CONFIG_DIR#nixosConfigurations.$HOST.config.system.build.toplevel.drvPath" >/dev/null
else
  echo "==> Flake evaluation (nix flake check --no-build --impure)"
  nix flake check --no-build --impure "$CONFIG_DIR"
fi

echo "==> All checks passed."
