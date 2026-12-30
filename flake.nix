{
  description = "Unified NixOS configuration for all machines";

  nixConfig = {
    extra-substituters = ["https://pkgs.aurorasilicon.org/nixos-aurora/cache"];
    extra-trusted-public-keys = ["aurora-nixos-1:ZxmPNEWsrzgXai+W+dlTE8cachb1xaatfXKK8X8go14="];
  };

  inputs = {
    # ------------------------------------------------------------------
    # asusg16 inputs (rolling nixos-unstable track)
    # ------------------------------------------------------------------
    asusg16-nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Stable packages used on asusg16 alongside the unstable base.
    asusg16-nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.05";

    # Bleeding-edge nixpkgs branch, compared by packages/deepseek-harness
    # against the nixos-unstable input so the newer deepseek-harness
    # wins automatically.
    asusg16-nixpkgs-master.url = "github:NixOS/nixpkgs/master";

    # Official DeepSeek Harness source. packages/deepseek-harness reads its
    # package.json version and uses this tree when it is newer than both
    # nixpkgs packages. `nixos-update-flake` bumps it with the rest of this
    # host's inputs; upstream has no flake.nix, so flake = false exposes the
    # source.
    asusg16-deepseek-harness-src = {
      url = "github:deepseek-ai/deepseek-harness";
      flake = false;
    };

    asusg16-home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    asusg16-vscode-server = {
      url = "github:nix-community/nixos-vscode-server";
    };

    asusg16-nix-flatpak.url = "github:gmodena/nix-flatpak";

    asusg16-lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    # strongtz master tracks the current kernel series (kernel-v7.3 as of
    # 2026-12). Keep boot.kernelPackages in hosts/asusg16/kernel in sync with
    # the kernel series this supports.
    asusg16-i915-sriov-dkms = {
      url = "github:strongtz/i915-sriov-dkms";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    asusg16-winapps = {
      url = "github:winapps-org/winapps";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    # ArtCraft Crafting Apps (storytold): 12 prebuilt pure-Rust creative apps
    # (photocraft, filmcraft, soundcraft, ...), packaged with autoPatchelf.
    # NixOS module provides programs.craftapps + the /usr/share/fonts link the
    # apps' text tools require (they ignore fontconfig).
    asusg16-nix-craftapps = {
      url = "github:olafkfreund/nix-craftapps";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    asusg16-nixvirt = {
      url = "github:AshleyYakeley/NixVirt";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    asusg16-nix-gaming-edge = {
      url = "github:powerofthe69/nix-gaming-edge";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    # PipeWire Soundpad (pwsp): open-source Linux-native Soundpad alternative.
    # Flake with a NixOS module (per-user daemon + GUI + CLI); follows our
    # nixpkgs so the Rust build stays on our toolchain.
    asusg16-pwsp = {
      url = "git+https://codeberg.org/melvi/pipewire-soundpad-nix";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    # Nuclear Option Mod Manager (NOMM), consumed as a flake input through
    # its NixOS module.
    asusg16-nomm = {
      url = "github:AP1028/NOMM";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    # Kimi Code CLI (MoonshotAI): upstream flake with a native single-binary
    # package. Follow our nixpkgs so its Node.js/pnpm toolchain matches the host.
    asusg16-kimi-code = {
      url = "github:MoonshotAI/kimi-code";
      inputs.nixpkgs.follows = "asusg16-nixpkgs";
    };

    # Clash Verge Rev packaging after nixpkgs dropped it as unmaintained.
    # Deliberately does not follow asusg16-nixpkgs so the package built by the
    # flake's CI matches the Cachix cache (clash-verge-nix.cachix.org).
    # Host-prefixed, so `nixos-update-flake` bumps it with the rest of the host.
    asusg16-clash-verge.url = "github:zhouzhinian/clash-verge-nix";

    # ------------------------------------------------------------------
    # macbook inputs (rolling nixos-unstable track)
    # ------------------------------------------------------------------
    macbook-nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Bleeding-edge nixpkgs branch, compared by packages/deepseek-harness.
    macbook-nixpkgs-master.url = "github:NixOS/nixpkgs/master";

    # Official DeepSeek Harness source.
    macbook-deepseek-harness-src = {
      url = "github:deepseek-ai/deepseek-harness";
      flake = false;
    };

    macbook-home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "macbook-nixpkgs";
    };

    macbook-nix-flatpak.url = "github:gmodena/nix-flatpak";

    # cpak (https://cpak.it): provision of the system authority/broker used by
    # Bottles' upstream ARM64 cpak package on the macbook.
    macbook-cpak = {
      url = "github:Containerpak/cpak/v2";
      inputs.nixpkgs.follows = "macbook-nixpkgs";
    };

    # Aurora NixOS (hardware-only module for hosts that keep their own nixpkgs).
    # Do NOT make its nixpkgs follow macbook-nixpkgs: Aurora's kernel, Mesa,
    # firmware and platform packages must match Aurora's own pinned nixpkgs to
    # hit its binary cache (https://pkgs.aurorasilicon.org/nixos-aurora/cache).
    macbook-aurora = {
      url = "github:aurora-silicon/nixos-aurora/channel-testing";
    };

    # Clash Verge Rev packaging after nixpkgs dropped it as unmaintained.
    # Host-prefixed, so `nixos-update-flake` bumps it with the rest of the host.
    # No nixos / cachix cache for aarch64, but keep upstream's own nixpkgs tree
    # for the package build (the flake's default module wiring depends on it).
    macbook-clash-verge.url = "github:zhouzhinian/clash-verge-nix";

    # ------------------------------------------------------------------
    # VM fleet inputs (stable nixos-26.05 track)
    # ------------------------------------------------------------------
    # Stable track prefers stability over rolling churn. Each VM has its own
    # nixpkgs lock entry; `nixos-update-flake` only moves the host it runs on.
    nixos-service-vm-nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixos-service-vm-home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixos-service-vm-nixpkgs";
    };
    nixos-service-vm-vscode-server = {
      url = "github:nix-community/nixos-vscode-server";
    };

    nixos-git-vm-nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixos-git-vm-home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixos-git-vm-nixpkgs";
    };
    nixos-git-vm-vscode-server = {
      url = "github:nix-community/nixos-vscode-server";
    };

    nixos-gpu-host-nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixos-gpu-host-home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixos-gpu-host-nixpkgs";
    };
    # Pinned source trees used by the gpu-host deployment:
    #   gpu-unlock: pre-driver tensor-core unlock kernel module.
    #   vLLM-2080Ti-Definitive: SM75 vLLM runtime, launcher and profiles.
    # Both are pinned to exact revisions for reproducible rebuilds.
    # gpu-unlock is pinned to the head of PR #294 against the upstream
    # fix/turing-loader-halt branch. The branch alone only fixes the
    # FALCON_CPUCTL.HALTED check and still times out with -110; PR #294 adds
    # the Turing two-write chain, DMACTL scrub wait and SEC2/FLR handling.
    # Switch back to upstream main once the Turing support is merged.
    nixos-gpu-host-gpu-unlock-src = {
      url = "github:RakkiPoni/Gpu_unlock-unlock-Turing-TU10x-with-the-two-write-chain/326ba8f26258555e24d17c49543f109b27c3e79d";
      flake = false;
    };
    nixos-gpu-host-vllm-2080ti-src = {
      url = "github:weicj/vLLM-2080Ti-Definitive/fb4c151689a71274100b4269e517faa2a7218f85";
      flake = false;
    };
    # nvdriver (clean-room nvidia_rs.ko) source pinned to master, paired with
    # the NixOS packaging from unmerged PR #113. The flake input is source
    # only; hosts/nixos-gpu-host/nvdriver owns the packaging and pins the
    # NVIDIA 580.178.04 userspace/GSP firmware that the Turing path needs.
    nixos-gpu-host-nvdriver-src = {
      url = "github:nvdriver/nvdriver/4b7278a59ec6c0260c93656e50ace534ba3fb3f6";
      flake = false;
    };
    nixos-gpu-host-rust-overlay = {
      url = "github:oxalica/rust-overlay/b444040d9bdb292abbd223922d24d57f7ee8b7cd";
      inputs.nixpkgs.follows = "nixos-gpu-host-nixpkgs";
    };

    nixos-webapp-vm-nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixos-webapp-vm-home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixos-webapp-vm-nixpkgs";
    };

    nixos-essential-vm-nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixos-essential-vm-home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixos-essential-vm-nixpkgs";
    };

    nixos-file-vm-nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixos-file-vm-home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixos-file-vm-nixpkgs";
    };
    nixos-file-vm-vscode-server = {
      url = "github:nix-community/nixos-vscode-server";
    };

    # ------------------------------------------------------------------
    # Shared frozen inputs
    # ------------------------------------------------------------------
    # These stay unprefixed on purpose: nixos-update-flake only updates
    # host-prefixed inputs, so the legacy toolchains and pinned package
    # snapshots below never move automatically. Bump them deliberately, then
    # re-test the affected packages.

    # Frozen snapshot of nixpkgs for cardwire only — the package and its whole
    # build environment (rustPlatform, bpf-linker, aya from the pinned
    # Cargo.lock) come from this revision, so updates cannot move cardwire
    # underneath a working GPU setup. Bump it deliberately, then re-test: Steam
    # client (blocked, UI up), a desktop-entry launch, and a game on the dGPU.
    # See modules/hardware/cardwire.nix "ROBUSTNESS NOTES".
    nixpkgs-cardwire.url = "github:NixOS/nixpkgs/d6524aaca2ff07876657ae2b323f24be4874944b";

    # LibreOffice pin for aarch64 hosts. Recent nixos-unstable revisions have
    # no cache.nixos.org entry for libreoffice-qt on aarch64-linux (Hydra lags
    # or fails the huge Qt build; x86_64 is unaffected), so following rolling
    # nixpkgs compiles LibreOffice from source for hours. This revision is the
    # last one whose LibreOffice (26.8.0.3) is cached and already in the local
    # store. Bump deliberately once Hydra publishes a newer aarch64 build.
    nixpkgs-libreoffice.url = "github:NixOS/nixpkgs/65fe9eae2b57c9cb7bfbe5f352944d01b5c5be0b";

    # Frozen pre-flake-update package set for the *-env sandboxes, one pin per
    # env so each can be bumped independently later (e.g. if a tool starts
    # needing a newer libc). They currently all point at the same proven rev.
    # Only game-env's native package set is deliberately excluded and follows
    # rolling nixpkgs. Its aarch64 x86_64/box64 helper library tree reuses
    # nixpkgs-box64 (and nixos-23-11 for libudev/libsystemd, whose libudev has
    # the LIBUDEV_247 tags symbol without pulling glibc's sigqueue).
    #
    # Cadence's emulated x86_64 tree additionally requires this rev's
    # toolchain: cross gcc 16.2.0 fails building libgomp
    # (-Werror=format-truncation), and the cross gtk+3 gtkdoc scanner
    # segfaults under qemu-user. Bump deliberately, then re-test a cadence-env
    # session (virtuoso start + a Spectre run).
    nixpkgs-cadence.url = "github:NixOS/nixpkgs/8ce4ef6cb6f871616146b9fe26d2a5ae594e94fe";
    nixpkgs-matlab.url = "github:NixOS/nixpkgs/8ce4ef6cb6f871616146b9fe26d2a5ae594e94fe";
    nixpkgs-synopsys.url = "github:NixOS/nixpkgs/8ce4ef6cb6f871616146b9fe26d2a5ae594e94fe";
    nixpkgs-box64.url = "github:NixOS/nixpkgs/8ce4ef6cb6f871616146b9fe26d2a5ae594e94fe";
    nixpkgs-xilinx.url = "github:NixOS/nixpkgs/8ce4ef6cb6f871616146b9fe26d2a5ae594e94fe";

    # Legacy GraalVM toolchain for asusg16. Pinned so legacy packages do not
    # move when a host's inputs are updated.
    nixos-23-11.url = "github:nixos/nixpkgs/205fd4226592cc83fd4c0885a3e4c9c400efabb5";

    # ComfyUI flake with NixOS service module + bundled comfy-kitchen
    # (NVFP4 / int8 ConvRot kernels) and pre-built PyTorch CUDA wheels.
    # Deliberately does NOT follow our nixpkgs: upstream's own pinned nixpkgs
    # matches the prebuilt store paths they publish to comfyui.cachix.org,
    # so we download instead of building (and their test suites pass there).
    #
    # AI STACK PIN (2026-08): frozen to the exact revs that built the
    # working ComfyUI stack (torch/xformers/flash-attn CUDA kernel
    # compiles take hours from source), so updates can never drag them into a
    # rebuild again. Bump deliberately by editing these two revs, re-running
    # `nix flake lock`, and re-applying the comfyui test-skip overrides from
    # modules/services/comfyui.nix git history (2026-08-25/26: astropy
    # IERS/hugemem skips, xformers MAX_JOBS).
    comfyui-nix = {
      url = "github:utensils/comfyui-nix/60cf396864c09e954f23b31c4637c2bb65ebe085";
      inputs.nixpkgs.url = "github:NixOS/nixpkgs/f13ff45afd1bb73e640eaa08a7066dbed07e3238";
    };
  };

  outputs = inputs @ {self, ...}: let
    # Inputs intentionally frozen and shared across hosts. They are excluded
    # from nixos-update-flake by name (only host-prefixed inputs are updated).
    pinnedInputs = {
      inherit
        (inputs)
        nixpkgs-cardwire
        nixpkgs-libreoffice
        nixpkgs-cadence
        nixpkgs-matlab
        nixpkgs-synopsys
        nixpkgs-box64
        nixpkgs-xilinx
        nixos-23-11
        comfyui-nix
        ;
    };

    # Host modules expect the legacy names (`nixpkgs`, `nixpkgs-master`, ...).
    # Give every host a private view of only the inputs that belong to it.
    hostInputs = {
      asusg16 =
        pinnedInputs
        // {
          nixpkgs = inputs.asusg16-nixpkgs;
          nixpkgs-stable = inputs.asusg16-nixpkgs-stable;
          nixpkgs-master = inputs.asusg16-nixpkgs-master;
          deepseek-harness-src = inputs.asusg16-deepseek-harness-src;
          winapps = inputs.asusg16-winapps;
          nix-craftapps = inputs.asusg16-nix-craftapps;
          nix-gaming-edge = inputs.asusg16-nix-gaming-edge;
          pwsp = inputs.asusg16-pwsp;
          kimi-code = inputs.asusg16-kimi-code;
          clash-verge = inputs.asusg16-clash-verge;
        };
      macbook =
        pinnedInputs
        // {
          nixpkgs = inputs.macbook-nixpkgs;
          nixpkgs-master = inputs.macbook-nixpkgs-master;
          deepseek-harness-src = inputs.macbook-deepseek-harness-src;
          aurora = inputs.macbook-aurora;
          clash-verge = inputs.macbook-clash-verge;
        };
      nixos-service-vm =
        pinnedInputs
        // {
          nixpkgs = inputs.nixos-service-vm-nixpkgs;
        };
      nixos-git-vm =
        pinnedInputs
        // {
          nixpkgs = inputs.nixos-git-vm-nixpkgs;
        };
      nixos-gpu-host =
        pinnedInputs
        // {
          nixpkgs = inputs.nixos-gpu-host-nixpkgs;
          gpu-unlock-src = inputs.nixos-gpu-host-gpu-unlock-src;
          vllm-2080ti-src = inputs.nixos-gpu-host-vllm-2080ti-src;
          nvdriver-src = inputs.nixos-gpu-host-nvdriver-src;
          rust-overlay = inputs.nixos-gpu-host-rust-overlay;
        };
      nixos-webapp-vm =
        pinnedInputs
        // {
          nixpkgs = inputs.nixos-webapp-vm-nixpkgs;
        };
      nixos-essential-vm =
        pinnedInputs
        // {
          nixpkgs = inputs.nixos-essential-vm-nixpkgs;
        };
      nixos-file-vm =
        pinnedInputs
        // {
          nixpkgs = inputs.nixos-file-vm-nixpkgs;
        };
    };
  in {
    nixosConfigurations = {
      asusg16 = inputs.asusg16-nixpkgs.lib.nixosSystem {
        specialArgs = {inputs = hostInputs.asusg16;};
        modules = [
          {nixpkgs.hostPlatform = "x86_64-linux";}
          ./hosts/asusg16/hardware-configuration.nix
          ./hosts/asusg16/default.nix
          ./modules/security/lan-vllm-certs.nix
          ./modules/security/homeserver-cert.nix

          inputs.asusg16-lanzaboote.nixosModules.lanzaboote
          inputs.asusg16-vscode-server.nixosModules.default
          inputs.asusg16-i915-sriov-dkms.nixosModules.default
          inputs.asusg16-nix-flatpak.nixosModules.nix-flatpak

          ./modules/packages/winapps.nix

          inputs.asusg16-home-manager.nixosModules.home-manager
          inputs.asusg16-nixvirt.nixosModules.default
          inputs.asusg16-pwsp.nixosModules.default
          inputs.asusg16-nix-craftapps.nixosModules.default
          inputs.asusg16-nomm.nixosModules.default
        ];
      };

      nixos-service-vm = inputs.nixos-service-vm-nixpkgs.lib.nixosSystem {
        specialArgs = {inputs = hostInputs.nixos-service-vm;};
        modules = [
          {nixpkgs.hostPlatform = "x86_64-linux";}
          inputs.nixos-service-vm-home-manager.nixosModules.home-manager
          ./hosts/nixos-service-vm/hardware-configuration.nix
          ./hosts/nixos-service-vm/default.nix

          inputs.nixos-service-vm-vscode-server.nixosModules.default
        ];
      };

      nixos-git-vm = inputs.nixos-git-vm-nixpkgs.lib.nixosSystem {
        specialArgs = {inputs = hostInputs.nixos-git-vm;};
        modules = [
          {nixpkgs.hostPlatform = "x86_64-linux";}
          inputs.nixos-git-vm-home-manager.nixosModules.home-manager
          ./hosts/nixos-git-vm/hardware-configuration.nix
          ./hosts/nixos-git-vm/default.nix

          inputs.nixos-git-vm-vscode-server.nixosModules.default
        ];
      };

      nixos-gpu-host = inputs.nixos-gpu-host-nixpkgs.lib.nixosSystem {
        specialArgs = {inputs = hostInputs.nixos-gpu-host;};
        modules = [
          {nixpkgs.hostPlatform = "x86_64-linux";}
          inputs.nixos-gpu-host-home-manager.nixosModules.home-manager
          ./hosts/nixos-gpu-host/hardware-configuration.nix
          ./hosts/nixos-gpu-host/default.nix
        ];
      };

      nixos-webapp-vm = inputs.nixos-webapp-vm-nixpkgs.lib.nixosSystem {
        specialArgs = {inputs = hostInputs.nixos-webapp-vm;};
        modules = [
          {nixpkgs.hostPlatform = "x86_64-linux";}
          inputs.nixos-webapp-vm-home-manager.nixosModules.home-manager
          ./hosts/nixos-webapp-vm/hardware-configuration.nix
          ./hosts/nixos-webapp-vm/default.nix
        ];
      };

      nixos-essential-vm = inputs.nixos-essential-vm-nixpkgs.lib.nixosSystem {
        specialArgs = {inputs = hostInputs.nixos-essential-vm;};
        modules = [
          {nixpkgs.hostPlatform = "x86_64-linux";}
          inputs.nixos-essential-vm-home-manager.nixosModules.home-manager
          ./hosts/nixos-essential-vm/hardware-configuration.nix
          ./hosts/nixos-essential-vm/default.nix
        ];
      };

      nixos-file-vm = inputs.nixos-file-vm-nixpkgs.lib.nixosSystem {
        specialArgs = {inputs = hostInputs.nixos-file-vm;};
        modules = [
          {nixpkgs.hostPlatform = "x86_64-linux";}
          inputs.nixos-file-vm-home-manager.nixosModules.home-manager
          ./hosts/nixos-file-vm/hardware-configuration.nix
          ./hosts/nixos-file-vm/default.nix

          inputs.nixos-file-vm-vscode-server.nixosModules.default
        ];
      };

      macbook = inputs.macbook-nixpkgs.lib.nixosSystem {
        specialArgs = {inputs = hostInputs.macbook;};
        modules = [
          {nixpkgs.hostPlatform = "aarch64-linux";}
          ./hosts/macbook/hardware-configuration.nix
          ./hosts/macbook/default.nix
          ./modules/security/lan-vllm-certs.nix

          inputs.macbook-aurora.nixosModules.hardware
          inputs.macbook-cpak.nixosModules.default
          inputs.macbook-nix-flatpak.nixosModules.nix-flatpak
          inputs.macbook-home-manager.nixosModules.home-manager
        ];
      };
    };
  };
}
