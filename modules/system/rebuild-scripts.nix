{host}: {
  config,
  lib,
  pkgs,
  ...
}: let
  configDir = config.local.configDir;
  username = config.local.username;

  flakeLock = builtins.fromJSON (builtins.readFile ../../flake.lock);
  rootInputs = flakeLock.nodes.${flakeLock.root}.inputs or {};
  hostNames = builtins.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../../hosts)
  );
  ownInputs =
    builtins.filter (name: lib.hasPrefix "${host}-" name) (builtins.attrNames rootInputs);
  allHostInputs =
    builtins.filter
    (name: lib.any (h: lib.hasPrefix "${h}-" name) hostNames)
    (builtins.attrNames rootInputs);

  # Two execution paths so the scripts work whether invoked directly, via sudo,
  # or via sudo-env:
  #   as_user  — run "normal user" commands (git, nix flake update) as the real
  #              user even when the script itself is running as root.
  #   run_root — run the privileged rebuild directly when already root, via
  #              sudo otherwise.
  helpers = ''
    CONFIG_DIR="${configDir}"
    MAIN_USER="${username}"
    if [ "$(id -u)" -eq 0 ]; then
      if [ -n "''${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        MAIN_USER="$SUDO_USER"
      fi
      as_user() { sudo -u "$MAIN_USER" -- "$@"; }
      run_root() { "$@"; }
    else
      as_user() { "$@"; }
      run_root() { sudo "$@"; }
    fi
  '';
in {
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "nixos-switch" ''
      set -euo pipefail
      ${helpers}
      as_user git config --global --add safe.directory "$CONFIG_DIR" 2>/dev/null || true
      cd "$CONFIG_DIR" || { echo "Error: Could not navigate to $CONFIG_DIR"; exit 1; }
      echo "Pulling latest changes..."
      as_user git pull --ff-only || echo "Warning: git pull failed, continuing with local changes..."
      echo "Staging files..."
      as_user git add --all
      echo "Checking repository..."
      run_root bash "$CONFIG_DIR/scripts/check.sh" "${host}"
      if as_user git diff --cached --quiet; then
        echo "No changes to commit."
      else
        COMMIT_MSG="Auto-commit from rebuild (${host}): $(date '+%Y-%m-%d %H:%M:%S')"
        echo "Committing changes: $COMMIT_MSG"
        as_user git commit -m "$COMMIT_MSG"
        echo "Pushing to remote..."
        if ! as_user git push; then
          echo -e "\n\e[33mWARNING: Git push failed! Local changes are saved. Continuing with the rebuild...\e[0m\n"
        else
          echo "Push successful."
        fi
      fi
      echo "Starting NixOS rebuild for ${host}..."
      run_root nixos-rebuild switch --impure --flake "$CONFIG_DIR#${host}"
    '')

    (pkgs.writeShellScriptBin "nixos-update-flake" ''
      set -euo pipefail
      ${helpers}
      cd "$CONFIG_DIR" || { echo "Error: Could not navigate to $CONFIG_DIR"; exit 1; }

      UPDATE_ALL=0
      case "''${1:-}" in
        --all) UPDATE_ALL=1 ;;
        "") ;;
        -h|--help)
          echo "Usage: nixos-update-flake [--all]"
          echo "  (no args)  update only flake inputs belonging to ${host}"
          echo "  --all      update flake inputs belonging to every host"
          exit 0
          ;;
        *)
          echo "Usage: nixos-update-flake [--all]" >&2
          exit 1
          ;;
      esac

      if [ "$UPDATE_ALL" -eq 1 ]; then
        INPUTS=(${lib.escapeShellArgs allHostInputs})
        echo "Updating flake inputs for all machines..."
      else
        INPUTS=(${lib.escapeShellArgs ownInputs})
        echo "Updating flake inputs for ${host}..."
      fi
      if [ "''${#INPUTS[@]}" -eq 0 ]; then
        echo "Error: no flake inputs selected for ${host}." >&2
        exit 1
      fi
      printf '  %s\n' "''${INPUTS[@]}"

      echo "Pulling latest changes..."
      as_user git pull --ff-only || echo "Warning: git pull failed, continuing with local changes..."
      as_user nix flake update "''${INPUTS[@]}"
      echo "Rebuilding..."
      exec nixos-switch
    '')
  ];
}
