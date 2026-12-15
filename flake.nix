{
  description = "Unified NixOS configuration for all machines";

  nixConfig = {
    extra-substituters = ["https://nixos-apple-silicon.cachix.org"];
    extra-trusted-public-keys = ["nixos-apple-silicon.cachix.org-1:8psDu5SA5dAD7qA0zMy5UT292TxeEPzIz8VVEr2Js20="];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Bleeding-edge nixpkgs branch, compared by packages/deepseek-harness
    # against the nixos-unstable `nixpkgs` input so the newer deepseek-harness
    # wins automatically.
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";

    # Official DeepSeek Harness source. packages/deepseek-harness reads its
    # package.json version and uses this tree when it is newer than both
    # nixpkgs packages. `nixos-update-flake` bumps it with the rest of the
    # flake; upstream has no flake.nix, so flake = false exposes the source.
    deepseek-harness-src = {
      url = "github:deepseek-ai/deepseek-harness";
      flake = false;
    };

    # Frozen snapshot of nixpkgs for cardwire only — the package and its whole
    # build environment (rustPlatform, bpf-linker, aya from the pinned
    # Cargo.lock) come from this revision, so `nix flake update` cannot move
    # cardwire underneath a working GPU setup. Bump it deliberately, then
    # re-test: Steam client (blocked, UI up), a desktop-entry launch, and a game
    # on the dGPU. See modules/hardware/cardwire.nix "ROBUSTNESS NOTES".
    nixpkgs-cardwire.url = "github:NixOS/nixpkgs/d6524aaca2ff07876657ae2b323f24be4874944b";

    # Stable track for the VM fleet: infrastructure wants stability, not
    # rolling churn. Eval-verified against all VM configs (2026-08).
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.05";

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
    # Only game-env is deliberately excluded and follows rolling nixpkgs.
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

    lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # strongtz master tracks the current kernel series (kernel-v7.3 as of
    # 2026-12). Keep boot.kernelPackages in hosts/asusg16/kernel in sync with
    # the kernel series this supports.
    i915-sriov-dkms = {
      url = "github:strongtz/i915-sriov-dkms";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    winapps = {
      url = "github:winapps-org/winapps";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # ArtCraft Crafting Apps (storytold): 12 prebuilt pure-Rust creative apps
    # (photocraft, filmcraft, soundcraft, ...), packaged with autoPatchelf.
    # NixOS module provides programs.craftapps + the /usr/share/fonts link the
    # apps' text tools require (they ignore fontconfig).
    nix-craftapps = {
      url = "github:olafkfreund/nix-craftapps";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-23-11.url = "github:nixos/nixpkgs/nixos-23.11";

    vscode-server = {
      url = "github:nix-community/nixos-vscode-server";
    };

    nix-flatpak.url = "github:gmodena/nix-flatpak";

    # cpak (https://cpak.it): OCI-image application format. Used on the macbook
    # for Bottles, whose only ARM64 packaging is the cpak release — Flathub's
    # com.usebottles.bottles is x86_64-only, and nixpkgs' `bottles` cannot even
    # evaluate on aarch64-linux (buildFHSEnv with multiArch = true needs the
    # i686 package set). The flake ships a NixOS module providing
    # services.cpak: the it.cpak.SystemAuthority1 D-Bus/polkit service and its
    # systemd units. See docs/bottles-asahi.md.
    cpak = {
      url = "github:Containerpak/cpak/v2";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    apple-silicon.url = "github:nix-community/nixos-apple-silicon";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Home Manager matching the stable track: the VM fleet builds from
    # nixpkgs-stable (26.05), so its home-manager must be release-26.05
    # (mismatch check would otherwise fire).
    home-manager-stable = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };

    nixvirt = {
      url = "github:AshleyYakeley/NixVirt";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-gaming-edge = {
      url = "github:powerofthe69/nix-gaming-edge";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # ComfyUI flake with NixOS service module + bundled comfy-kitchen
    # (NVFP4 / int8 ConvRot kernels) and pre-built PyTorch CUDA wheels.
    # Deliberately does NOT follow our nixpkgs: upstream's own pinned nixpkgs
    # matches the prebuilt store paths they publish to comfyui.cachix.org,
    # so we download instead of building (and their test suites pass there).
    #
    # AI STACK PIN (2026-08): frozen to the exact revs that built the
    # working gpu-vm comfyui stack (torch/xformers/flash-attn CUDA kernel
    # compiles take hours from source), so `nix flake update` can never
    # drag them into a rebuild again. Bump deliberately by editing these
    # two revs, re-running `nix flake lock`, and re-applying the comfyui
    # test-skip overrides from modules/services/comfyui.nix git history
    # (2026-08-25/26: astropy IERS/hugemem skips, xformers MAX_JOBS).
    # PipeWire Soundpad (pwsp): open-source Linux-native Soundpad alternative.
    # Flake with a NixOS module (per-user daemon + GUI + CLI); follows our
    # nixpkgs so the Rust build stays on our toolchain.
    pwsp = {
      url = "git+https://codeberg.org/melvi/pipewire-soundpad-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    comfyui-nix = {
      url = "github:utensils/comfyui-nix/60cf396864c09e954f23b31c4637c2bb65ebe085";
      inputs.nixpkgs.url = "github:NixOS/nixpkgs/f13ff45afd1bb73e640eaa08a7066dbed07e3238";
    };
  };

  outputs = inputs @ {
    self,
    nixpkgs,
    nixpkgs-stable,
    lanzaboote,
    i915-sriov-dkms,
    vscode-server,
    nix-flatpak,
    apple-silicon,
    cpak,
    home-manager,
    home-manager-stable,
    nixvirt,
    comfyui-nix,
    ...
  }: {
    nixosConfigurations = {
      asusg16 = nixpkgs.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          ./hosts/asusg16/hardware-configuration.nix
          ./hosts/asusg16/default.nix
          ./modules/security/lan-vllm-certs.nix
          ./modules/security/homeserver-cert.nix

          lanzaboote.nixosModules.lanzaboote
          vscode-server.nixosModules.default
          i915-sriov-dkms.nixosModules.default
          nix-flatpak.nixosModules.nix-flatpak

          ./modules/packages/winapps.nix

          home-manager.nixosModules.home-manager
          nixvirt.nixosModules.default
          inputs.pwsp.nixosModules.default
          inputs.nix-craftapps.nixosModules.default
        ];
      };

      nixos-service-vm = nixpkgs-stable.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          home-manager-stable.nixosModules.home-manager
          ./hosts/nixos-service-vm/hardware-configuration.nix
          ./hosts/nixos-service-vm/default.nix

          vscode-server.nixosModules.default
        ];
      };

      nixos-git-vm = nixpkgs-stable.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          home-manager-stable.nixosModules.home-manager
          ./hosts/nixos-git-vm/hardware-configuration.nix
          ./hosts/nixos-git-vm/default.nix

          vscode-server.nixosModules.default
        ];
      };

      nixos-gpu-vm = nixpkgs-stable.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          home-manager-stable.nixosModules.home-manager
          ./hosts/nixos-gpu-vm/hardware-configuration.nix
          ./hosts/nixos-gpu-vm/default.nix

          vscode-server.nixosModules.default
        ];
      };

      nixos-gpu-host = nixpkgs-stable.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          home-manager-stable.nixosModules.home-manager
          ./hosts/nixos-gpu-host/hardware-configuration.nix
          ./hosts/nixos-gpu-host/default.nix

          vscode-server.nixosModules.default
        ];
      };

      nixos-webapp-vm = nixpkgs-stable.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          home-manager-stable.nixosModules.home-manager
          ./hosts/nixos-webapp-vm/hardware-configuration.nix
          ./hosts/nixos-webapp-vm/default.nix
        ];
      };

      nixos-essential-vm = nixpkgs-stable.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          home-manager-stable.nixosModules.home-manager
          ./hosts/nixos-essential-vm/hardware-configuration.nix
          ./hosts/nixos-essential-vm/default.nix
        ];
      };

      nixos-file-vm = nixpkgs-stable.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          home-manager-stable.nixosModules.home-manager
          ./hosts/nixos-file-vm/hardware-configuration.nix
          ./hosts/nixos-file-vm/default.nix

          vscode-server.nixosModules.default
        ];
      };

      nixos-internal-vm = nixpkgs-stable.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "x86_64-linux"; }
          home-manager-stable.nixosModules.home-manager
          ./hosts/nixos-internal-vm/hardware-configuration.nix
          ./hosts/nixos-internal-vm/default.nix

          vscode-server.nixosModules.default
        ];
      };

      macbook = nixpkgs.lib.nixosSystem {
        specialArgs = {inherit inputs;};
        modules = [
          { nixpkgs.hostPlatform = "aarch64-linux"; }
          ./hosts/macbook/hardware-configuration.nix
          ./hosts/macbook/default.nix

          apple-silicon.nixosModules.default
          cpak.nixosModules.default
          nix-flatpak.nixosModules.nix-flatpak
          home-manager.nixosModules.home-manager
        ];
      };
    };
  };
}
