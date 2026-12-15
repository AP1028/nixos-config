{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  # Sakura is built from a frozen nixpkgs snapshot instead of nixpkgs-unstable.
  #
  # Why: with WebKitGTK 2.54 (nixpkgs-unstable) the pet window never paints its portrait
  # renderer surface -- the staged `.visual-renderer-surface` stays invisible while the
  # plain DOM surfaces (bubble, composer) render, on both XWayland and native Wayland,
  # with no error reported by the app. The upstream release baseline is WebKitGTK 2.4x;
  # the pinned snapshot ships 2.52.6, where the same package renders the character.
  #
  # The whole package must come from the one snapshot: the shell links GTK3/GLib/WebKitGTK
  # directly, and mixing WebKitGTK from a different nixpkgs instance would load two GTK3
  # copies into the same process.
  pinned =
    (inputs.nixpkgs-cardwire.legacyPackages.${pkgs.stdenv.hostPlatform.system}).extend
    (final: prev: {
      # inline-snapshot 0.34.2's doc-snapshot tests fail deterministically (3/1402), which
      # takes down every python package that lists it in checkInputs -- here the MCP stack
      # (mcp -> starlette/fastapi) and openai. Same workaround as
      # modules/packages/inline-snapshot-fix.nix applies to nixpkgs-unstable.
      pythonPackagesExtensions =
        prev.pythonPackagesExtensions
        ++ [
          (pyFinal: pyPrev: {
            inline-snapshot = pyPrev.inline-snapshot.overridePythonAttrs (_: {
              doCheck = false;
            });
          })
        ];
    });

  cfg = config.programs.sakura;
in {
  options.programs.sakura = {
    enable = lib.mkEnableOption "Sakura, an AI desktop pet (Runtime v2)";

    gdkBackend = lib.mkOption {
      type = lib.types.enum [
        "wayland"
        "x11"
        "auto"
      ];
      default = "wayland";
      description = ''
        GDK backend the wrapper forces for Sakura.

        `wayland` is the default: WebKitGTK 2.52 (the pinned WebKit) crashes on
        X11 with NVIDIA's egl-wayland vendor library, while it renders the pet
        correctly on native Wayland. Use `x11` only with a WebKitGTK build that
        survives its X11 EGL initialisation; `auto` leaves GDK_BACKEND unset.
      '';
    };

    # SakuraTTS CPU runtime (the engine behind the built-in `sakura.tts.sakuratts`
    # provider). Upstream only publishes prebuilt bundles for Windows x64 and Apple
    # silicon, so Linux uses its documented source install: this package builds the
    # uv-locked CPU environment and exposes the `sakuratts` CLI, which serves a
    # GPT-SoVITS-compatible HTTP API that the GPT-SoVITS plugin can connect to.
    sakuratts = {
      enable = lib.mkEnableOption "the SakuraTTS CPU inference runtime";

      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.callPackage ../../packages/sakuratts {};
        description = "SakuraTTS runtime package providing the `sakuratts` CLI.";
      };

      modelDirectory = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/home/tianyixia/.local/share/sakuratts/models/voice-cpu";
        description = ''
          Directory holding converted CPU model assets (INT8 GPT sidecar plus FP32
          acoustic resources, see upstream `docs/cpu-amd.md`) and the reference audio.

          When set, a systemd user service keeps `sakuratts serve` running. When left
          null the package is installed and the service is not started, which is useful
          for a first manual `sakuratts doctor` run.
        '';
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 9880;
        description = "Loopback port for the GPT-SoVITS-compatible HTTP API.";
      };

      runtimeMode = lib.mkOption {
        type = lib.types.enum [
          "direct"
          "managed"
        ];
        default = "managed";
        description = ''
          `direct` loads the model at startup. `managed` keeps the HTTP service up and
          starts the inference process on demand, releasing it again after idling, which
          is what the desktop pet wants.
        '';
      };

      idleSleepSeconds = lib.mkOption {
        type = lib.types.ints.positive;
        default = 60;
        description = "Managed mode: release the inference process after this many idle seconds.";
      };
    };

    # Official GPT-SoVITS (upstream RVC-Boss) as a CUDA API server: the supported GPU
    # voice path on Linux. Manually started, mutually exclusive with SakuraTTS.
    gpt-sovits = {
      enable = lib.mkEnableOption "the official GPT-SoVITS API server (CUDA)";

      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.callPackage ../../packages/gpt-sovits {};
        description = "GPT-SoVITS package providing the `gpt-sovits-api` entry point.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 9880;
        description = "Loopback port for the GPT-SoVITS v2 HTTP API.";
      };

      dataDirectory = lib.mkOption {
        type = lib.types.str;
        default = "%h/.local/share/gpt-sovits";
        description = ''
          Working directory for the API server: tts_infer config, GPT/SoVITS weights and
          reference audio. It is created on start; populate it before using voice.
        '';
      };

      configFile = lib.mkOption {
        type = lib.types.str;
        default = "%h/.local/share/gpt-sovits/GPT_SoVITS/configs/tts_infer.yaml";
        description = "tts_infer YAML passed to the API server with -c.";
      };
    };

    voiceUser = lib.mkOption {
      type = lib.types.str;
      default = "tianyixia";
      description = ''
        User the voice services run as. The same user may start and stop the two units
        with plain `systemctl start <unit>` without authentication.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pinned.callPackage ../../packages/sakura {inherit (cfg) gdkBackend;};
      defaultText = lib.literalExpression ''
        inputs.nixpkgs-cardwire.legacyPackages.''${pkgs.stdenv.hostPlatform.system}.callPackage ../../packages/sakura {inherit (cfg) gdkBackend;}
      '';
      description = ''
        The Sakura package to install.

        The wrapped binary carries its own Python runtime, GTK/WebKit
        environment and tray-icon library, so no extra session configuration is
        required. User data (characters, settings, plugin dependency roots
        installed on demand with the bundled uv) lives under
        `$XDG_DATA_HOME/Sakura`.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Sakura is an X11/XWayland desktop-pet overlay: the shell pins its windows
    # to absolute positions and captures the screen through X11. It switches GDK
    # to x11 on its own when GDK_BACKEND is unset, which is the supported
    # configuration.
    environment.systemPackages =
      [cfg.package]
      ++ lib.optional cfg.sakuratts.enable cfg.sakuratts.package
      ++ lib.optional cfg.gpt-sovits.enable cfg.gpt-sovits.package;

    # Voice backends are *system* units (so `systemctl start sakuratts` works without
    # --user) that run as the desktop user. They are started manually, listen on the same
    # loopback port, and `Conflicts=` makes starting one stop the other. The polkit rule
    # below lets that user manage exactly these two units without a password.
    systemd.services.sakuratts = lib.mkIf cfg.sakuratts.enable {
      description = "SakuraTTS CPU inference service (GPT-SoVITS compatible API)";
      conflicts = ["gpt-sovits.service"];
      serviceConfig = {
        Type = "simple";
        User = cfg.voiceUser;
        Group = config.users.users.${cfg.voiceUser}.group;
        WorkingDirectory = config.users.users.${cfg.voiceUser}.home;
        Environment = ["HOME=${config.users.users.${cfg.voiceUser}.home}"];
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${config.users.users.${cfg.voiceUser}.home}/.local/share/sakuratts/logs";
        ExecStart = lib.concatStringsSep " " [
          "${cfg.sakuratts.package}/bin/sakuratts"
          "serve"
          (lib.escapeShellArg (
            if cfg.sakuratts.modelDirectory != null
            then cfg.sakuratts.modelDirectory
            else "${config.users.users.${cfg.voiceUser}.home}/.local/share/sakuratts/models/voice-cpu"
          ))
          "--backend cpu"
          "--host 127.0.0.1"
          "--port ${toString cfg.sakuratts.port}"
          "--runtime-mode ${cfg.sakuratts.runtimeMode}"
          "--idle-sleep-seconds ${toString cfg.sakuratts.idleSleepSeconds}"
          "--log-file ${config.users.users.${cfg.voiceUser}.home}/.local/share/sakuratts/logs/sakuratts.log"
        ];
        Restart = "on-failure";
        RestartSec = 5;
        RestartPreventExitStatus = "1";
      };
    };

    systemd.services.gpt-sovits = lib.mkIf cfg.gpt-sovits.enable {
      description = "GPT-SoVITS API server (CUDA)";
      conflicts = ["sakuratts.service"];
      serviceConfig = {
        Type = "simple";
        User = cfg.voiceUser;
        Group = config.users.users.${cfg.voiceUser}.group;
        WorkingDirectory = config.users.users.${cfg.voiceUser}.home;
        Environment = ["HOME=${config.users.users.${cfg.voiceUser}.home}"];
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${config.users.users.${cfg.voiceUser}.home}/.local/share/gpt-sovits";
        ExecStart = lib.concatStringsSep " " [
          "${cfg.gpt-sovits.package}/bin/gpt-sovits-api"
          "-a 127.0.0.1"
          "-p ${toString cfg.gpt-sovits.port}"
          "-c ${lib.replaceStrings ["%h"] [config.users.users.${cfg.voiceUser}.home] cfg.gpt-sovits.configFile}"
        ];
        Restart = "on-failure";
        RestartSec = 5;
        RestartPreventExitStatus = "1";
      };
    };

    security.polkit.extraConfig = lib.mkIf (cfg.sakuratts.enable || cfg.gpt-sovits.enable) ''
      // Let the desktop user start/stop the two voice units without authentication.
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            (action.lookup("unit") == "sakuratts.service" ||
             action.lookup("unit") == "gpt-sovits.service") &&
            subject.user == "${cfg.voiceUser}") {
          return polkit.Result.YES;
        }
      });
    '';
  };
}
