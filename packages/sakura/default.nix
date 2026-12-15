# Sakura Desktop Pet — Runtime v2 (https://github.com/Rvosy/Sakura)
#
# Upstream ships a Tauri shell (Rust, GTK3/WebKitGTK 4.1) plus a Python "core
# host". A packaged install is one directory tree (the "distribution root")
# that must sit next to the shell executable:
#
#   sakura  runtime-manifest.json  VERSION  python/  core/  plugins/
#
# The shell derives the root from its own executable path and enforces the
# layout at startup (desktop/src-tauri/src/platform/runtime_locator.rs and
# core_host_runtime.rs::validate_runtime_layout): the manifest, the Python
# interpreter, its site-packages and core/app/core_host/__main__.py must all
# resolve below that directory. This package therefore builds the tree under
# $out/libexec/sakura and points the wrapped $out/bin/sakura at it.
#
# Why the Python tree looks the way it does:
#  - The interpreter must be a *real file* inside the root (it is canonicalized
#    and must stay within it), so the Nixpkgs interpreter binary is copied in.
#  - CPython then resolves its stdlib from <prefix>/lib/python3.12, so that
#    directory is rebuilt as a symlink farm pointing at the Nix Python env;
#    site-packages is a real directory whose entries link into the store. Both
#    still canonicalize inside the root.
#  - The core host is started with `-I` (isolated), so the deps must come from
#    the site-packages the shell adds to sys.path; PYTHONPATH/PYTHONHOME would
#    be ignored.
#
# Python dependencies: the core itself only needs PyYAML and py7zz (7-Zip
# archives, pinned in upstream's packaging/requirements-linux-x64.lock). The
# built-in plugins declare their own deps and upstream pre-installs them at
# release time into plugins/dependencies/<plugin id>/ with a small marker file
# the core validates; this package stages all four of those roots from Nixpkgs
# (plus ./mcp.nix for the MCP stack, which Nixpkgs does not carry at 2.x).
#
# Only x86_64-linux is packaged: upstream publishes runtime manifests for
# windows-x64, macos-arm64 and linux-x64 only, and the shell refuses to start on
# any other target.
#
# Notes for future bumps:
#  - version/rev/hash live in `finalAttrs`; `cargoHash` must be refreshed when
#    desktop/src-tauri/Cargo.lock changes (build once with lib.fakeHash).
#  - packaging/requirements-linux-x64.lock is the source of truth for the
#    Python pins; keep py7zz.nix in sync and re-check the plugin dependency
#    versions below.
#  - Keep GDK_BACKEND unset in the session: the shell switches to X11 itself,
#    while the WebKitGTK/GTK3 Wayland path reports a negative device pixel ratio
#    for its webviews and lays the UI out in a zero-width viewport.
{
  lib,
  fetchFromGitHub,
  rustPlatform,
  pkg-config,
  makeWrapper,
  wrapGAppsHook3,
  python312,
  uv,
  alsa-lib,
  dbus,
  gdk-pixbuf,
  glib,
  glib-networking,
  gtk3,
  libayatana-appindicator,
  libgbm,
  libsoup_3,
  pipewire,
  webkitgtk_4_1,
  # GDK backend baked into the wrapper: "wayland", "x11" or "auto" (unset).
  #
  # WebKitGTK 2.52 (the version this package is pinned to) crashes on X11 on NVIDIA
  # systems: WebKit::Display::initializeGLDisplayX11 asks EGL for a display and the
  # NVIDIA egl-wayland vendor ends up calling into libwayland with no Wayland display
  # (SIGSEGV in wl_proxy_create_wrapper). The same build renders the pet correctly on
  # native Wayland, so the wrapper selects Wayland by default.
  gdkBackend ? "wayland",
}: let
  py7zz = python312.pkgs.callPackage ./py7zz.nix {};
  mcpStack = python312.pkgs.callPackage ./mcp.nix {};

  # Core runtime: mirrors upstream's packaging/requirements-linux-x64.lock
  # (pyyaml + py7zz; uv is shipped as the python/tools/uv binary).
  corePython = python312.withPackages (ps: [ps.pyyaml py7zz]);

  # Pre-installed dependency roots for the built-in plugins. The runtime looks
  # these up by the plugin *id* declared in plugin.yaml (see upstream's
  # tools/release/stage_distribution.py:_manifest_plugin_id), not by directory
  # name, so the attribute names below are ids and `directory` is the sibling
  # directory under plugins/builtin.
  #
  pluginDependencies = {
    "sakura.model.openai_compatible" = {
      directory = "sakura_model_openai_compatible";
      python = python312.withPackages (
        ps: [
          ps.openai
          ps.httpx
          ps.socksio
        ]
      );
    };
    "sakura.web" = {
      directory = "sakura_web";
      python = python312.withPackages (
        ps: [
          ps.httpx
          ps.socksio
        ]
      );
    };
    "sakura.tts.sakuratts" = {
      directory = "sakura_sakuratts";
      python = python312.withPackages (
        ps: [
          ps.py7zr
          py7zz
        ]
      );
    };
    "sakura.mcp" = {
      directory = "sakura_mcp";
      python = python312.withPackages (
        ps: [
          mcpStack.mcp
          mcpStack.httpx2
          ps.socksio
        ]
      );
    };
  };

  # Exactly the bundled set from tools/release/stage_distribution.py.
  builtinPlugins = [
    "sakura_assistant"
    "sakura_asr_hub"
    "sakura_mcp"
    "sakura_model_openai_compatible"
    "sakura_portrait"
    "sakura_sakuratts"
    "sakura_screen_awareness"
    "sakura_tts_hub"
    "sakura_web"
  ];

  sitePackages = python312.sitePackages;
in
  rustPlatform.buildRustPackage (finalAttrs: {
    pname = "sakura";
    version = "1.3.6";

    src = fetchFromGitHub {
      owner = "Rvosy";
      repo = "Sakura";
      tag = "v${finalAttrs.version}";
      hash = "sha256-hl0dQ/j+oZTinVKOqnitJV72XVEnwwYFcf59oXFAijc=";
    };

    # The crate is not at the source root: `cargoRoot` locates Cargo.lock for the
    # vendor setup, `buildAndTestSubdir` runs cargo in the crate directory.
    cargoRoot = "desktop/src-tauri";
    buildAndTestSubdir = "desktop/src-tauri";
    cargoHash = "sha256-34udaytFdofopCir8AxcjDtmQ+6TXjSAGYt7Vkx+ihg=";

    doCheck = false;

    # The pet's portrait is drawn by a plugin renderer module that the page imports from
    # the sakura-character:// custom scheme, and the staged renderer surface is only
    # revealed once the whole mount/commit chain settles. On WebKitGTK several links in
    # that chain can stall indefinitely (custom-scheme module import, image decode, the
    # native hit-test invoke, and the requestAnimationFrame paint barrier that closes the
    # native transition), which leaves the pet with no portrait at all while the plain
    # DOM surfaces (bubble/composer) keep rendering. These patches bound each wait, retry
    # the module import once, and put the CORS header on protocol error responses so
    # failures surface instead of being reported as opaque CORS denials.
    patches = [
      ./portrait-module-retry.patch
      ./portrait-paint-fallback.patch
      ./portrait-renderer-resilience.patch
      ./portrait-protocol-cors.patch
    ];

    nativeBuildInputs = [
      pkg-config
      rustPlatform.bindgenHook # pipewire-sys/libspa-sys
      makeWrapper
      wrapGAppsHook3
    ];

    buildInputs = [
      alsa-lib # rodio/cpal (ASR audio)
      dbus
      gdk-pixbuf
      glib
      glib-networking # libsoup TLS backend
      gtk3
      libayatana-appindicator # tray icon, dlopen'd at runtime
      libgbm # xcap screen capture
      libsoup_3
      pipewire # xcap Wayland capture
      webkitgtk_4_1 # Tauri webview
    ];

    # Upstream keeps the settings window hidden until the theme snapshot applies.
    # The wrapper has to be created by hand: wrapGAppsHook3 would otherwise also
    # wrap everything under $out/libexec, including python/bin/python3, breaking
    # the runtime layout the shell validates.
    dontWrapGApps = true;

    installPhase = ''
      runHook preInstall

      root="$out/libexec/sakura"
      mkdir -p "$root"/{core,plugins/builtin,plugins/dependencies} \
        "$root/python/bin" "$root/python/tools" \
        "$root/python/lib/python3.12/site-packages" "$out/bin"

      # Shell binary: lives in the distribution root, because the shell uses its
      # own directory as the packaged runtime root.
      install -Dm755 "$(find . -type f -name sakura -path '*/release/sakura' -print -quit)" \
        "$root/sakura"

      # The manifest is compiled into the shell; the copy it reads at startup must
      # parse to the same values.
      install -Dm644 desktop/src-tauri/runtime-layouts/linux-x64/runtime-manifest.json \
        "$root/runtime-manifest.json"
      install -Dm644 VERSION "$root/VERSION"

      # Python core host. `core` is the imported application root; `plugins` is
      # its sibling in a packaged distribution.
      cp -r app "$root/core/app"
      for plugin in ${lib.escapeShellArgs builtinPlugins}; do
        cp -r "plugins/builtin/$plugin" "$root/plugins/builtin/$plugin"
      done
      find "$root" -name __pycache__ -type d -prune -exec rm -rf {} +
      rm -rf "$root"/plugins/builtin/*/native/target

      # Interpreter: a real file inside the root (the shell canonicalizes it and
      # requires it to stay there). Its prefix is then $root/python, so the stdlib
      # and site-packages are rebuilt below that path.
      install -Dm755 "${corePython}/bin/python3.12" "$root/python/bin/python3"
      for entry in "${corePython}/lib/python3.12"/*; do
        if [ "$(basename "$entry")" != site-packages ]; then
          ln -s "$entry" "$root/python/lib/python3.12/"
        fi
      done
      for entry in "${corePython}/${sitePackages}"/*; do
        ln -s "$entry" "$root/python/lib/python3.12/site-packages/"
      done

      # Tools the core runs directly: uv (plugin dependency installs) and 7zz.
      ln -s "${uv}/bin/uv" "$root/python/tools/uv"
      ln -s "${uv}/bin/uvx" "$root/python/tools/uvx"
      ln -s "${py7zz}/${sitePackages}/py7zz/bin/7zz" "$root/python/tools/7zz"

      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          pluginId: dep: ''
            # Bundled dependency root: the marker is what PluginDependencyRoots
            # validates at startup, and the directory name must be the plugin id
            # from plugin.yaml (checked here so an upstream rename fails the build
            # instead of silently disabling the plugin).
            declared_id="$(sed -n 's/^id: *//p' "plugins/builtin/${dep.directory}/plugin.yaml" | head -n1)"
            if [ "$declared_id" != "${pluginId}" ]; then
              echo "plugin id mismatch: ${dep.directory} declares '$declared_id', expected '${pluginId}'" >&2
              exit 1
            fi
            mkdir -p "$root/plugins/dependencies/${pluginId}"
            for entry in "${dep.python}/${sitePackages}"/*; do
              ln -s "$entry" "$root/plugins/dependencies/${pluginId}/"
            done
            printf '%s\n' '{"python": "3.12", "schemaVersion": 1}' \
              >"$root/plugins/dependencies/${pluginId}/.sakura-dependencies.json"
          ''
        )
        pluginDependencies
      )}

      install -Dm644 desktop/src-tauri/icons/icon.png \
        "$out/share/icons/hicolor/512x512/apps/sakura.png"
      install -Dm644 ${./sakura.desktop} "$out/share/applications/sakura.desktop"
      ln -s "$root/sakura" "$out/bin/sakura"

      runHook postInstall
    '';

    postFixup = ''
      # GTK/WebKit environment (schemas, pixbuf loaders, typelibs, GIO modules)
      # plus the dlopen'd appindicator library for the tray icon.
      wrapProgram "$out/libexec/sakura/sakura" \
        "''${gappsWrapperArgs[@]}" \
        --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath [libayatana-appindicator]} \
        ${lib.optionalString (gdkBackend != "auto") "--set GDK_BACKEND ${gdkBackend}"}
    '';

    meta = {
      description = "Desktop pet agent framework with screen awareness and plugin support";
      homepage = "https://github.com/Rvosy/Sakura";
      license = lib.licenses.mit;
      maintainers = [];
      # Upstream only ships runtime manifests for windows-x64, macos-arm64 and
      # linux-x64; the packaged shell aborts on any other target.
      platforms = ["x86_64-linux"];
      mainProgram = "sakura";
    };
  })
