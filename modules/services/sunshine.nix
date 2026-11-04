{
  config,
  lib,
  pkgs,
  ...
}: let
  # PipeWire node names for the analog output and Sunshine's stereo virtual
  # sink.  Sunshine creates the virtual sink itself when it starts.
  analogSink = "alsa_output.pci-0000_00_1f.3.analog-stereo";
  sunshineSink = "sink-sunshine-stereo";

  # While a stream is active Sunshine makes its own null sink the default (so
  # the stream receives all application audio) and restores the analog sink
  # afterwards.  A combine sink chosen as the default would therefore never
  # see the audio.  This helper mirrors the virtual sink's monitor ports onto
  # the analog sink on demand, so the streamed audio is also audible on the
  # speakers/headphones.
  sunshineAudioMirror = pkgs.writeShellApplication {
    name = "sunshine-audio-mirror";
    runtimeInputs = with pkgs; [pipewire gnugrep gawk];
    text = ''
      analog="${analogSink}"
      virtual="${sunshineSink}"
      channels=(FL FR)

      usage() {
        echo "usage: sunshine-audio-mirror [on|off|toggle|status]" >&2
      }

      is_linked() {
        local src=$1 dst=$2
        pw-link -l 2>/dev/null | awk -v src="$src" -v dst="$dst" '
          $0 == src { block = 1; next }
          block && /^[^[:space:]]/ { block = 0 }
          block && /^[[:space:]]+\|-> / {
            sub(/^[[:space:]]+\|-> /, "")
            if ($0 == dst) found = 1
          }
          END { exit(found ? 0 : 1) }
        '
      }

      check_nodes() {
        local outputs inputs
        outputs=$(pw-link -o 2>/dev/null || true)
        inputs=$(pw-link -i 2>/dev/null || true)
        if ! grep -qx "$virtual:monitor_FL" <<<"$outputs"; then
          echo "error: $virtual not found; is Sunshine running?" >&2
          return 1
        fi
        if ! grep -qx "$analog:playback_FL" <<<"$inputs"; then
          echo "error: $analog not found" >&2
          return 1
        fi
      }

      link_on() {
        check_nodes || return 1
        local status=0 ch src dst
        for ch in "''${channels[@]}"; do
          src="$virtual:monitor_$ch"
          dst="$analog:playback_$ch"
          if is_linked "$src" "$dst"; then
            echo "already linked   $src -> $dst"
          elif pw-link "$src" "$dst"; then
            echo "linked           $src -> $dst"
          else
            echo "failed           $src -> $dst" >&2
            status=1
          fi
        done
        return "$status"
      }

      link_off() {
        local status=0 ch src dst
        for ch in "''${channels[@]}"; do
          src="$virtual:monitor_$ch"
          dst="$analog:playback_$ch"
          if is_linked "$src" "$dst"; then
            if pw-link -d "$src" "$dst"; then
              echo "unlinked         $src -> $dst"
            else
              echo "failed to unlink $src -> $dst" >&2
              status=1
            fi
          else
            echo "not linked       $src -> $dst"
          fi
        done
        return "$status"
      }

      show_status() {
        local ch src dst
        for ch in "''${channels[@]}"; do
          src="$virtual:monitor_$ch"
          dst="$analog:playback_$ch"
          if is_linked "$src" "$dst"; then
            echo "linked:     $src -> $dst"
          else
            echo "not linked: $src -> $dst"
          fi
        done
      }

      case "''${1:-on}" in
        on) link_on ;;
        off) link_off ;;
        toggle)
          if is_linked "$virtual:monitor_FL" "$analog:playback_FL" &&
            is_linked "$virtual:monitor_FR" "$analog:playback_FR"; then
            link_off
          else
            link_on
          fi
          ;;
        status) show_status ;;
        -h | --help)
          usage
          exit 0
          ;;
        *)
          usage
          exit 2
          ;;
      esac
    '';
  };
in {
  # Sunshine game streaming server (Moonlight compatible)
  services.sunshine = {
    enable = true;
    autoStart = true;
    capSysAdmin = true; # CAP_SYS_ADMIN for KMS capture on Wayland
    openFirewall = true;
  };

  # Grant access to /dev/uinput (controller emulation) and /dev/input
  users.users.${config.local.username}.extraGroups = ["input"];
  hardware.uinput.enable = true;

  # Sunshine's KMS capture only reads the primary plane. KWin 6.7 enables
  # overlay planes by default on i915/Xe, which offloads window surfaces to
  # planes kmsgrab can't see: in the stream, an interacted/damaged window shows
  # only its frame (the content area shows what's behind it). Force KWin to
  # composite everything into the primary plane instead.
  environment.sessionVariables.KWIN_USE_OVERLAYS = "0";

  # Manual helper for making the stream audible on the analog output:
  #   sunshine-audio-mirror on|off|toggle|status
  environment.systemPackages = [sunshineAudioMirror];
}
