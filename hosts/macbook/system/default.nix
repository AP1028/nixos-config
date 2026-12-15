{
  pkgs,
  lib,
  ...
}: {
  nix.settings.experimental-features = ["nix-command" "flakes"];
  nixpkgs.config.allowUnfree = true;

  system.stateVersion = "25.11";

  # box64 0.4.4: newer than nixpkgs' 0.4.2 — DynaCache fixes, deferred signal
  # support, reworked Alt Address handling (relevant for the Cadence hang).
  #
  # fex 2608: newer than nixpkgs' 2605 (fixes a fmt-12 build break), plus the
  # 16K-pagesize jemalloc fix and a FEXInterpreter compat symlink (muvm's
  # guest looks for the old binary name). FEX only runs on 4K-page kernels,
  # so it is used inside the muvm microVM.
  nixpkgs.overlays = [
    (final: prev: {
      box64 = prev.box64.overrideAttrs (old: {
        version = "0.4.4";
        src = prev.fetchFromGitHub {
          owner = "ptitSeb";
          repo = "box64";
          tag = "v0.4.4";
          hash = "sha256-vcF3zYONE1P3DcXoo9PEETMDTA08QQi042SHt+hAT+Q=";
        };
      });

      fex = prev.fex.overrideAttrs (old: {
        version = "2610";
        src = prev.fetchFromGitHub {
          owner = "FEX-Emu";
          repo = "FEX";
          tag = "FEX-2610";
          hash = "sha256-woTzApJKXAkdxIRMhxu9UO0eXGMJseMUUnhZ4Vb5zgA=";
          leaveDotGit = true;
          postFetch = old.src.postFetch or "";
        };
        patches =
          (old.patches or [])
          ++ [
            # Fix FEX JIT dropping the FS/GS segment base on vector memory stores
            # (MOVD/MOVQ/MOVNT*). Cadence's saSecurity/VSM TLS code uses
            # `%fs:-offset` SSE stores, which faulted because the FS base was
            # never added. See modules/env/fex-fs-segment-store-fix.patch.
            ../../../modules/env/fex-fs-segment-store-fix.patch
            # Implement muvm's MergedRootFS option: hide the RootFS prefix from
            # /proc/<pid>/maps so the guest sees /usr/lib64/libc.so.6 (not
            # /run/fex-emu/rootfs/usr/lib64/libc.so.6). saSecurity parses maps
            # and rejects the prefixed path. See modules/env/fex-merged-rootfs.patch.
            ../../../modules/env/fex-merged-rootfs.patch
            # Gate hardware-TSO usage behind FEX_DISABLE_HARDWARE_TSO so we can
            # test whether the muvm guest's PR_SET_MEM_MODEL_TSO is broken (see
            # the boost::serialization static-init spin). modules/env/fex-tso-disable-gate.patch
            ../../../modules/env/fex-tso-disable-gate.patch
            # Diagnostic: dump the guest register state (SpillSRA) + a frame-walk
            # backtrace on SIGSEGV/SIGBUS/SIGILL/SIGUSR1 so a spinning/crashing
            # process can be inspected with `kill -11 <pid>` / `kill -USR1 <pid>`.
            # modules/env/fex-crash-diag.patch
            ../../../modules/env/fex-crash-diag.patch
            # Diagnostic: log every guest execve (path+argv) when FEX_EXECVE_LOG
            # is set, to trace the MPS-daemon spawn path from virtuoso.
            ../../../modules/env/fex-execve-log.patch
          ];
        postPatch =
          (old.postPatch or "")
          + ''
            # This host runs a 16K-page kernel; jemalloc compiled with the
            # default LG_PAGE=12 (4K) refuses to run ("Unsupported system page
            # size").
            substituteInPlace External/jemalloc_glibc/pregen/include/jemalloc/internal/jemalloc_internal_defs.h \
              --replace-fail "#define LG_PAGE 12" "#define LG_PAGE 14"
          '';
        postInstall =
          (old.postInstall or "")
          + ''
            # muvm's guest looks for `FEXInterpreter` when setting up binfmt;
            # FEX 2608 renamed the interpreter binary to `FEX`.
            ln -sf FEX $out/bin/FEXInterpreter
          '';
      });

      # Add a `--no-network` flag so cadence-env can run the VM without any
      # network interface (Cadence phones home and otherwise hangs on connect
      # timeouts). See modules/env/muvm-no-network.patch.
      muvm = prev.muvm.overrideAttrs (old: {
        patches =
          (old.patches or [])
          ++ [
            ../../../modules/env/muvm-no-network.patch
          ];
      });
    })
  ];

  # Transparent x86_64 execution via box64 (needed by cadence-env: Cadence's
  # launchers are ksh scripts that exec x86_64 ELFs mid-chain — a native
  # script cannot run those without a kernel handler, and box64 cannot run
  # scripts itself).
  boot.binfmt.registrations.box64 = {
    interpreter = "${pkgs.box64}/bin/box64";
    recognitionType = "magic";
    offset = 0;
    magicOrExtension = "\\x7fELF\\x02\\x01\\x01\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x02\\x00\\x3e\\x00";
    mask = "\\xff\\xff\\xff\\xff\\xff\\xfe\\xfe\\x00\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xfe\\xff\\xff\\xff";
  };

  # Bound the time spent waiting for user-session processes that ignore
  # SIGTERM (Electron/Flatpak apps, e.g. io.github.yucling.open-orpheus, and
  # waydroid's session/portal): user@.service otherwise keeps deactivating for
  # its 120s timeout, /run/user/1000 and /home stay busy, and the shutdown
  # looks hung until the power button is held.  10s here, 10s in the user
  # manager for the stuck unit itself; after that both are SIGKILLed.
  systemd.user.settings.Manager.DefaultTimeoutStopSec = "10s";
  systemd.services."user@".serviceConfig.TimeoutStopSec = "10s";
}
