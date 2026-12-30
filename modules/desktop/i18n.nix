{
  config,
  lib,
  pkgs,
  ...
}: let
  # On KDE Wayland, KWin must launch fcitx5 itself (Virtual Keyboard / InputMethod)
  # so it receives the Wayland input-method socket and keyboard grab. A separately
  # autostarted fcitx5 steals the single-instance D-Bus name without that channel,
  # which leaves every native Wayland app unable to type Chinese and leaves the
  # toggle keys (Ctrl+Space, Super+Space) dead outside XIM apps like WeChat.
  # Keep an autostart entry for X11 / non-KDE sessions, where nothing hosts it.
  fcitx5Autostart = pkgs.writeShellScript "fcitx5-autostart" ''
    if [ "''${XDG_CURRENT_DESKTOP:-}" = "KDE" ] && [ "''${XDG_SESSION_TYPE:-}" = "wayland" ]; then
      exit 0
    fi
    exec ${config.i18n.inputMethod.package}/bin/fcitx5
  '';
in {
  i18n.inputMethod = {
    enable = true;
    type = "fcitx5";
    fcitx5.waylandFrontend = true;
    fcitx5.addons = with pkgs; [
      qt6Packages.fcitx5-chinese-addons
      fcitx5-gtk
      kdePackages.fcitx5-qt
    ];
  };

  # KWin merges /etc/xdg/kwinrc as system defaults below ~/.config/kwinrc.
  # Without InputMethod pointing at a X-KDE-Wayland-VirtualKeyboard desktop
  # entry, KWin never spawns/connects fcitx5 and does not forward text-input-v3
  # or key events to it.
  environment.etc."xdg/kwinrc".text = ''
    [Wayland]
    InputMethod=${config.i18n.inputMethod.package}/share/applications/org.fcitx.Fcitx5.desktop
    VirtualKeyboardEnabled=true
  '';

  home-manager.users.${config.local.username}.xdg.configFile = {
    # Mask fcitx5's package-provided autostart entry; fcitx5-autostart below
    # re-adds it only when KWin is not hosting the input method.
    "autostart/org.fcitx.Fcitx5.desktop".text = ''
      [Desktop Entry]
      Type=Application
      Name=Fcitx 5
      Hidden=true
    '';
    "autostart/fcitx5-autostart.desktop".text = ''
      [Desktop Entry]
      Type=Application
      Name=Fcitx 5
      Comment=Start Fcitx 5 outside of KDE Wayland (where KWin hosts it)
      Exec=${fcitx5Autostart}
      Terminal=false
      NoDisplay=true
      X-KDE-autostart-after=panel
    '';
  };

  services.automatic-timezoned.enable = false;
}
