#!/usr/bin/env bash
set -euo pipefail

CONFIG_DIR="$(cd "$(dirname "$0")" && pwd)"

# Two execution paths so the script works directly, via sudo, or via sudo-env:
#   as_user  — run "normal user" commands (git, file creation) as the repo owner
#              even when the script itself is running as root.
#   run_root — run privileged commands directly when already root, via sudo
#              otherwise.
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
  run_root() { "$@"; }
else
  REPO_USER="$(whoami)"
  as_user() { "$@"; }
  run_root() { sudo "$@"; }
fi
HOST=""
AUTO_REPLACE=0
AUTO_ABORT=0
AUTO_PUSH_ONLY=0
AUTO_LOCAL_NIX=0

usage() {
  echo "Usage: $0 [--host=HOST | HOST] [--replace-hardware | --abort-hardware | --replace-push-only]" >&2
  echo "  --host=HOST         Rebuild the given host (no auto-detect / selection prompt)" >&2
  echo "  --replace-hardware  Auto-choose 'replace' when /etc/nixos hardware config differs" >&2
  echo "  --abort-hardware    Auto-choose 'abort' when /etc/nixos hardware config differs" >&2
  echo "  --replace-push-only Auto-choose 'replace + push only': publish the hardware config" >&2
  echo "                      to the repo but skip the NixOS rebuild" >&2
  echo "  --auto-local-nix    Auto-create local.nix with the current user (no prompt)" >&2
  echo "  (no flags)          Interactive prompts as before" >&2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --host=*)
      if [ -n "$HOST" ]; then
        echo "Host specified twice: '$HOST' and '${1#*=}'" >&2
        exit 1
      fi
      HOST="${1#*=}"
      ;;
    --host)
      shift
      if [ -n "$HOST" ]; then
        echo "Host specified twice: '$HOST' and '${1:-}'" >&2
        exit 1
      fi
      HOST="${1:-}"
      ;;
    --replace-hardware) AUTO_REPLACE=1 ;;
    --abort-hardware) AUTO_ABORT=1 ;;
    --replace-push-only) AUTO_PUSH_ONLY=1 ;;
    --auto-local-nix) AUTO_LOCAL_NIX=1 ;;
    -h|--help) usage; exit 0 ;;
    -*)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
    *)
      if [ -n "$HOST" ]; then
        echo "Host specified twice: '$HOST' and '$1'" >&2
        exit 1
      fi
      HOST="$1"
      ;;
  esac
  shift
done

if [ "$AUTO_REPLACE" -eq 1 ] && [ "$AUTO_ABORT" -eq 1 ]; then
  echo "Error: --replace-hardware and --abort-hardware are mutually exclusive." >&2
  exit 1
fi
if [ "$AUTO_REPLACE" -eq 1 ] && [ "$AUTO_PUSH_ONLY" -eq 1 ]; then
  echo "Error: --replace-hardware and --replace-push-only are mutually exclusive." >&2
  exit 1
fi
if [ "$AUTO_ABORT" -eq 1 ] && [ "$AUTO_PUSH_ONLY" -eq 1 ]; then
  echo "Error: --abort-hardware and --replace-push-only are mutually exclusive." >&2
  exit 1
fi

# Discover machines from the hosts/ directory (each host is hosts/<name>/default.nix)
AVAILABLE_HOSTS=()
for d in "$CONFIG_DIR"/hosts/*/; do
  [ -f "${d}default.nix" ] && AVAILABLE_HOSTS+=("$(basename "$d")")
done
if [ "${#AVAILABLE_HOSTS[@]}" -eq 0 ]; then
  echo "No hosts found under $CONFIG_DIR/hosts/" >&2
  exit 1
fi

if [ -z "$HOST" ]; then
  CURRENT_HOSTNAME="$(hostname)"
  if [[ " ${AVAILABLE_HOSTS[*]} " == *" $CURRENT_HOSTNAME "* ]]; then
    HOST="$CURRENT_HOSTNAME"
    echo "Auto-detected host: $HOST (from hostname: $CURRENT_HOSTNAME)"
  else
    echo "Could not auto-detect host from hostname: $CURRENT_HOSTNAME"
    echo ""
    echo "Select a host to rebuild:"
    for i in "${!AVAILABLE_HOSTS[@]}"; do
      echo "  $((i+1))) ${AVAILABLE_HOSTS[$i]}"
    done
    read -rp "Enter number (1-${#AVAILABLE_HOSTS[@]}): " choice
    # Plain numeric range check: the old regex character class broke once the
    # host list reached 10 entries (e.g. [1-10] matches only "0"/"1").
    if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#AVAILABLE_HOSTS[@]}" ]; then
      HOST="${AVAILABLE_HOSTS[$((choice-1))]}"
    else
      echo "Invalid selection."
      exit 1
    fi
  fi
fi

# --- Hardware-configuration consistency check (quick VM deployment) ---
# On a freshly installed machine, /etc/nixos is a real directory holding the
# hardware-configuration.nix generated at install time. If it differs from the
# host's tracked copy, offer to sync it into the repo (and publish via git) or
# abort. When /etc/nixos already points at this repo (e.g. this machine), the
# files are the same by construction and this check is skipped.
if [ -e /etc/nixos/hardware-configuration.nix ] &&
   [ "$(readlink -f /etc/nixos 2>/dev/null)" != "$CONFIG_DIR" ]; then
  REPO_HW="$CONFIG_DIR/hosts/$HOST/hardware-configuration.nix"
  if [ -f "$REPO_HW" ] && cmp -s /etc/nixos/hardware-configuration.nix "$REPO_HW"; then
    echo "hardware-configuration.nix for '$HOST' matches /etc/nixos — continuing."
  else
    echo ""
    echo "hardware-configuration.nix mismatch for host '$HOST':"
    echo "  /etc/nixos/hardware-configuration.nix  (generated at install)"
    echo "  $REPO_HW  (tracked in this repo)"
    echo ""
    echo "1) Replace the tracked hardware-configuration.nix with the /etc/nixos one"
    echo "   (git pull first, then commit & push, then rebuild)"
    echo "2) Abort"
    echo "3) Replace the tracked hardware-configuration.nix, commit & push only"
    echo "   (publish a fresh host's config; skip the NixOS rebuild)"
    if [ "$AUTO_REPLACE" -eq 1 ]; then
      hw_choice=1
      echo "(auto-selected: 1 — replace hardware configuration)"
    elif [ "$AUTO_ABORT" -eq 1 ]; then
      hw_choice=2
      echo "(auto-selected: 2 — abort)"
    elif [ "$AUTO_PUSH_ONLY" -eq 1 ]; then
      hw_choice=3
      echo "(auto-selected: 3 — replace & push only, no rebuild)"
    else
      read -rp "Choose (1-3): " hw_choice
    fi
    case "$hw_choice" in
      1|3)
        # Sync the repo with upstream BEFORE touching the file, so the
        # replacement is committed on top of the latest remote state.
        if command -v git >/dev/null 2>&1; then
          if (cd "$CONFIG_DIR" && as_user timeout 30 git pull --ff-only) >/dev/null 2>&1; then
            echo "git pull: OK"
          else
            echo "warning: git pull skipped (unavailable or timed out)"
          fi
        else
          echo "warning: git not found — hardware-configuration.nix will be updated locally only"
        fi

        as_user mkdir -p "$(dirname "$REPO_HW")"
        as_user cp /etc/nixos/hardware-configuration.nix "$REPO_HW"
        echo "Replaced: $REPO_HW"

        if command -v git >/dev/null 2>&1; then
          # -f: this may be a brand-new host whose hardware-configuration.nix
          # has never existed in the repo — force-stage it so it is tracked
          # even if some ignore rule would otherwise skip it.
          if (cd "$CONFIG_DIR" && as_user git add -f "hosts/$HOST/hardware-configuration.nix"); then
            if (cd "$CONFIG_DIR" && as_user git diff --cached --quiet); then
              echo "git: no changes to commit"
            else
                  if (cd "$CONFIG_DIR" && as_user git commit -m "Update hardware-configuration.nix for $HOST from /etc/nixos install"); then
                echo "git commit: OK"
              elif ! (cd "$CONFIG_DIR" && as_user git config user.email >/dev/null 2>&1 &&
                      as_user git config user.name >/dev/null 2>&1); then
                # The commit failed and no identity is configured for this repo.
                # Prompt for one (defaults are the auto-set values); if there is
                # no TTY, auto-set the repo-local identity and continue.
                DEFAULT_NAME="NixOS ${HOST}"
                DEFAULT_EMAIL="nixos@${HOST}.local"
                if [ -t 0 ]; then
                  echo ""
                  echo "git commit failed: no identity is configured for this repo."
                  read -rp "Git name [${DEFAULT_NAME}]: " GIT_NAME
                  read -rp "Git email [${DEFAULT_EMAIL}]: " GIT_EMAIL
                  GIT_NAME="${GIT_NAME:-$DEFAULT_NAME}"
                  GIT_EMAIL="${GIT_EMAIL:-$DEFAULT_EMAIL}"
                else
                  GIT_NAME="$DEFAULT_NAME"
                  GIT_EMAIL="$DEFAULT_EMAIL"
                  echo "git: no TTY — auto-setting repo-local identity (${GIT_NAME} <${GIT_EMAIL}>)"
                fi
                if (cd "$CONFIG_DIR" && as_user git config user.name "$GIT_NAME" &&
                    as_user git config user.email "$GIT_EMAIL"); then
                  echo "git: identity set repo-locally to ${GIT_NAME} <${GIT_EMAIL}>"
              if (cd "$CONFIG_DIR" && as_user git commit -m "Update hardware-configuration.nix for $HOST from /etc/nixos install"); then
                    echo "git commit: OK"
                  else
                    echo "warning: git commit failed after setting identity — see error above" >&2
                  fi
                else
                  echo "warning: could not set git identity — see error above" >&2
                fi
              else
                echo "warning: git commit failed — see error above" >&2
              fi
            fi
          else
            echo "warning: git add failed — see error above" >&2
          fi
          if (cd "$CONFIG_DIR" && as_user timeout 30 git push); then
            echo "git push: OK"
          else
            echo "warning: git push skipped (unavailable or timed out)" >&2
          fi
        else
          echo "warning: git not found — hardware-configuration.nix will be updated locally only"
        fi

        if [ "$hw_choice" -eq 3 ]; then
          echo ""
          echo "Done — hardware configuration published; NixOS rebuild skipped."
          exit 0
        fi
        ;;
      2)
        echo "Aborted. Re-run once /etc/nixos/hardware-configuration.nix is sorted out." >&2
        exit 1
        ;;
      *)
        echo "Invalid selection."
        exit 1
        ;;
    esac
  fi
fi

# Symlink /etc/nixos → this config directory (standard NixOS convention)
if [ "$(readlink -f /etc/nixos 2>/dev/null)" != "$CONFIG_DIR" ]; then
  if [ -e /etc/nixos ] || [ -L /etc/nixos ]; then
    echo "Backing up existing /etc/nixos to /etc/nixos-bak..."
    run_root mv /etc/nixos /etc/nixos-bak
  fi
  echo "Linking /etc/nixos → $CONFIG_DIR"
  run_root ln -s "$CONFIG_DIR" /etc/nixos
fi

# First run: create local.nix from the tracked template
if [ ! -f "$CONFIG_DIR/local.nix" ]; then
  if [ "$AUTO_LOCAL_NIX" -eq 1 ]; then
    MAIN_USER="$REPO_USER"
    echo "Auto-creating local.nix with current user: $MAIN_USER"
  else
    DEFAULT_USER="$REPO_USER"
    echo ""
    echo "First time setup: configure the main user for this machine."
    read -rp "Username [${DEFAULT_USER}]: " MAIN_USER
    MAIN_USER="${MAIN_USER:-$DEFAULT_USER}"
  fi
  # Path substitution first: 'main-user' inside the path would otherwise be
  # rewritten by the username substitution below, leaving a wrong configDir.
  sed -e "s|/home/main-user/nixos-config|$CONFIG_DIR|" \
      -e "s|main-user|$MAIN_USER|g" \
      -e "s|Main User|$MAIN_USER|g" \
      "$CONFIG_DIR/local.nix.template" | as_user tee "$CONFIG_DIR/local.nix" >/dev/null
  echo "Created local.nix with username: $MAIN_USER, configDir: $CONFIG_DIR"
fi

cd "$CONFIG_DIR" || { echo "Error: Could not navigate to $CONFIG_DIR"; exit 1; }

echo "Running repository checks..."
as_user bash "$CONFIG_DIR/scripts/check.sh" "$HOST"

echo "Starting NixOS rebuild for $HOST..."
# --accept-flake-config: don't prompt to trust the flake-declared nixConfig
# (nixos-apple-silicon.cachix.org substituter + public key) on first build.
run_root nixos-rebuild switch --impure --accept-flake-config --flake "$CONFIG_DIR#$HOST"
