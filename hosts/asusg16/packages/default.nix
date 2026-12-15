# Pins (due to dependency breakage on nixos-unstable):
#   clash-verge — unpinned as of 2.5.2 (2.5.1 blank proxy regression); flake
#   input old-nixpkgs kept as fallback pin if a future version breaks again

{
  pkgs,
  lib,
  inputs,
  ...
}: let
  docSkillsNode = pkgs.callPackage ../../../packages/document-skills-node { };
  dsh = pkgs.callPackage ../../../packages/deepseek-harness {
    deepseek-harness-master =
      inputs.nixpkgs-master.legacyPackages.${pkgs.stdenv.hostPlatform.system}.deepseek-harness;
    deepseek-harness-src = inputs.deepseek-harness-src;
  };
  # `dsh-tui` is the same CLI on the dedicated dsh-tui profile; the
  # @deepseek-harness-tui/dsh-tui bundle layer installed there supplies the
  # terminal front door. A standalone wrapper package, not a bin/ file baked
  # into the harness build, so changing the alias never recompiles dsh.
  dshTui = pkgs.writeShellScriptBin "dsh-tui" ''
    exec ${dsh}/bin/dsh --profile dsh-tui "$@"
  '';
in {
  imports = [
    ../../../modules/packages/common

    ./craftapps.nix

    ../../../modules/packages/graalvm.nix
    ../../../modules/packages/wechat.nix
    ../../../modules/packages/steam.nix
    ../../../modules/packages/flatpak-bottles.nix
    ../../../modules/packages/flatpak-baidunetdisk.nix
    ../../../modules/packages/flatpak-flatseal.nix
    ../../../modules/packages/flatpak-netease.nix
    ../../../modules/packages/r2modman.nix
    ../../../modules/packages/davinci.nix
    ../../../modules/packages/opencode.nix
    ../../../modules/packages/codex.nix
    ../../../modules/packages/wpsoffice.nix
    ../../../modules/packages/controller-rebind.nix
    ../../../modules/packages/apfs.nix
    ../../../modules/packages/sakura.nix
  ];

  environment.systemPackages = with pkgs; [
    (pkgs.callPackage ../../../packages/ysm-java { })
    dsh
    dshTui
    # Amulet pins numpy~=1.17 and unstable dropped numpy 1.x: keep the whole
    # Amulet Python stack on the stable track instead of mixing nixpkgs.
    ((import inputs.nixpkgs-stable {
        system = pkgs.stdenv.hostPlatform.system;
        config.allowUnfree = true;
      })
      .callPackage ../../../packages/amulet-map-editor { })
    (pkgs.callPackage ../../../packages/virtuoso-cli { })
    # The Reims vGPU QEMU fork and its macOS guest were dropped (see
    # docs/reims-vgpu.md); packages/reims-vgpu is left in the tree unreferenced
    # rather than wired into any host.
    llvm
    spirv-tools
    brightnessctl
    dialog
    iproute2
    libnotify
    netcat-openbsd

    brave
    firefox
    mpv
    vlc
    ffmpeg
    kdePackages.okular
    marktext
    rayburst
    qbittorrent
    qalculate-qt
    pinta
    peazip
    audacity
    easyeffects
    (whisper-cpp.override { cudaSupport = true; }) # local speech-to-text, CUDA-accelerated for lecture transcription
    poppler-utils

    discord
    feishu
    zoom-us

    (hmcl.overrideAttrs (old: {
      runtimeDeps = old.runtimeDeps ++ [ pkgs.stdenv.cc.cc.lib ];
    }))
    owmods-cli
    owmods-gui
    steam-run
    umu-launcher
    appimage-run
    gamescope
    (prismlauncher.override {
      jdks = with pkgs; [
        temurin-bin-8
        temurin-bin-17
        temurin-bin-21
        temurin-bin-25
        graalvm-ce_21
        graalvmPackages.graalvm-oracle_17
        graalvmPackages.graalvm-oracle_25
      ];
    })

    # Xwayland with the composite restore blit NOPed - workaround for the
    # Cadence-close DE freeze (docs/cadence-freeze.md). hiPrio shadows the real
    # xwayland's bin/Xwayland in /run/current-system/sw/bin, which is the
    # path kwin launches.
    (lib.hiPrio (pkgs.callPackage ../../../packages/patched-xwayland.nix {
      # Follow the rolling nixpkgs xwayland. The nixpkgs-cadence pin was only
      # needed while the damage-walk patch was active; that patch is now
      # commented out because xwayland 24.1.15 has the upstream root-cause fix.
      # xwayland =
      #   inputs.nixpkgs-cadence.legacyPackages.${pkgs.stdenv.hostPlatform.system}.xwayland;
    }))

    freecad
    blender

    alejandra
    clang
    gcc
    gdb
    gnumake
    valgrind
    neovim
    nixd
    tmux
    universal-ctags
    vscode

    graalvmPackages.graalvm-oracle_25
    graalvmPackages.graalvm-oracle_17
    graalvm-ce_21
    temurin-bin-8
    temurin-bin-17
    (lib.hiPrio temurin-bin-21)
    temurin-bin-25

    pkgsCross.riscv32-embedded.buildPackages.gcc
    spike
    dtc
    yosys
    # verilator 5.052's SystemC smoke test fails against this nixpkgs'
    # systemc 3.0.2 (C++ ABI mismatch, undefined sc_api_version C++20
    # symbols); commented out until upstream fixes it.
    # verilator

    # Python deps for the ZCode document skills (pdf/docx/pptx/xlsx):
    # reportlab/pypdf/pymupdf/pikepdf/pdfplumber = pdf core, python-docx/
    # python-pptx/defusedxml = office editing, openpyxl/xlsxwriter/pandas =
    # spreadsheets, matplotlib = charts, markitdown = text extraction,
    # pyhanko = pdf signatures, pypdfium2 = pdf rendering, playwright = HTML→PDF
    (python3.withPackages (ps: with ps; [
      dbus-python pdftotext pygobject3 tkinter
      reportlab pypdf pymupdf pikepdf pdfplumber
      defusedxml python-docx python-pptx openpyxl xlsxwriter pandas
      matplotlib markitdown pyhanko pypdfium2 playwright
    ]))

    # Node modules for the document skills (docx-js/pptxgenjs/playwright/pdf-lib/
    # sharp) - see packages/document-skills-node; NODE_PATH/PLAYWRIGHT_BROWSERS_PATH
    # below wire them into node and playwright.
    nodejs
    docSkillsNode
    # dsh-superagent prerequisites: pnpm builds/installs the bundle (`dsh plugin`
    # forwards to pnpm in the profile directory) and gh >= 2.48 is the GitHub CLI
    # the agent's `gh-agent` wrapper drives. See docs/superagent-install.md.
    pnpm
    gh
    # pdf skill extras: ghostscript (compress), ocrmypdf (OCR), diff-pdf
    # (compare), tectonic (LaTeX route; downloads its package cache on first run)
    ghostscript
    ocrmypdf
    diff-pdf
    tectonic

    gimp3-with-plugins
    go-musicfox
    krita
    obs-studio
    obs-studio-plugins.obs-vkcapture
    bili-live-tool
    bilibili
    bilibili-tui
    biliup-rs

    aircrack-ng
    freerdp
    iw
    openconnect
    openvpn
    usbutils
    wirelesstools
    zenmap

    parsec-bin
    moonlight-qt

    distrobox
    nvitop

    # nixpkgs postInstall copies bin/rpc-server, but llama.cpp b10000+ installs
    # it as ggml-rpc-server; point the rename at the installed path instead.
    # ((llama-cpp.override {
    #   cudaSupport = true;
    #   rpcSupport = true;
    # }).overrideAttrs (old: {
    #   # b10331: adds DeepSeek V4 DSpark speculative decoding (PR #25784),
    #   # which the MXFP4 cluster uses to batch-verify 5 tokens per pass.
    #   version = "10331";
    #   src = fetchFromGitHub {
    #     owner = "ggml-org";
    #     repo = "llama.cpp";
    #     tag = "b10331";
    #     hash = "sha256-0uquzGXrLbuFFUauNl0R9tjfxLt5UBEC4cqNHnmdux4=";
    #     leaveDotGit = true;
    #     postFetch = old.src.postFetch;
    #   };
    #   # stable split-graph uids so the RPC graph cache (GRAPH_RECOMPUTE) engages
    #   patches = (old.patches or [ ]) ++ [ ../../../packages/patches/rpc-graph-cache.patch ../../../packages/patches/rpc-dspark-draft-path.patch ../../../packages/patches/rpc-debug-tensor-name.patch ../../../packages/patches/rpc-dsv4-compressed-cpu.patch ../../../packages/patches/rpc-server-repack.patch ];
    #   # b10331 moved the rpc-server to tools/rpc (target ggml-rpc-server) and
    #   # only installs it with LLAMA_TOOLS_INSTALL=ON
    #   cmakeFlags = old.cmakeFlags ++ [ "-DLLAMA_TOOLS_INSTALL=ON" ];
    #   npmDeps = fetchNpmDeps {
    #     name = "llama-cpp-10331-npm-deps";
    #     src = fetchFromGitHub {
    #       owner = "ggml-org";
    #       repo = "llama.cpp";
    #       tag = "b10331";
    #       hash = "sha256-0uquzGXrLbuFFUauNl0R9tjfxLt5UBEC4cqNHnmdux4=";
    #       leaveDotGit = true;
    #       postFetch = old.src.postFetch;
    #     };
    #     patches = [ ../../../packages/patches/rpc-graph-cache.patch ];
    #     preBuild = ''
    #       pushd tools/ui
    #     '';
    #     hash = "sha256-FHvd2bMvBc9EXrJEzu8EN78oUVSLcOKYCc0232V+L4A=";
    #   };
    #   postInstall = builtins.replaceStrings
    #     ["cp bin/rpc-server $out/bin/llama-rpc-server"]
    #     ["cp $out/bin/ggml-rpc-server $out/bin/llama-rpc-server"]
    #     old.postInstall;
    # }))

    # Kirikiri2 runtime (reAAAq/KrKr2-Next): Flutter front end over a native
    # engine, packaged in packages/krkr2-next. The engine carries local patches
    # (dependency fixes, Kirikiri scrambled scripts, node-flipped/shifted frame
    # readback); libunrar is unfree, covered by allowUnfree.
    (pkgs.callPackage ../../../packages/krkr2-next/app.nix {
      flutter347 = pkgs.flutter347;
      engine = pkgs.callPackage ../../../packages/krkr2-next/engine.nix { };
    })

    texliveFull
    dotnet-sdk_9

    quota
    smartmontools
    e2fsprogs
    ntfsprogs

    acpica-tools
    powertop
    linuxPackages_latest.turbostat

    libreoffice-qt-stable

    wireshark
    wireshark-cli

    speedtest
    speedtest-cli

    tigervnc
    tcsh
    ksh
  ];

  environment.sessionVariables = {
    # document-skills-node: bare `require('docx')` etc. resolves from here
    NODE_PATH = "${docSkillsNode}/lib/node_modules";
    PLAYWRIGHT_BROWSERS_PATH = "${docSkillsNode}/share/playwright-browsers";
  };

  programs.java = {
    enable = true;
    package = pkgs.zulu21;
  };

  programs.nix-ld.enable = true;
  programs.nix-ld.libraries = with pkgs; [ stdenv.cc.cc.lib ];

  # AI desktop pet: overlay window pinned over the desktop, screen awareness,
  # plugins. Needs an OpenAI-compatible endpoint + a character pack, both
  # configured in the app (data lives in ~/.local/share/Sakura).
  programs.sakura.enable = true;
  # SakuraTTS CPU runtime for the pet's voice output. The GPT-SoVITS plugin connects to
  # it as an existing HTTP service (upstream publishes no Linux bundle, and the plugin's
  # own installer needs conda). Set `programs.sakura.sakuratts.modelDirectory` to a
  # prepared CPU model directory to have the systemd user service start automatically.
  programs.sakura.sakuratts.enable = true;
  # Official GPT-SoVITS API server on the RTX (CUDA). Both voice backends are manual
  # systemd user services on port 9880; starting one stops the other:
  #   systemctl --user start sakuratts     # CPU SakuraTTS
  #   systemctl --user start gpt-sovits    # GPU GPT-SoVITS
  # gpt-sovits needs a one-time runtime install first: gpt-sovits-install
  programs.sakura.gpt-sovits.enable = true;
}
