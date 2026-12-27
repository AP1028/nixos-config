# Import once; inert until hardware.nvidia.package is an nvdriver package (lib.nvidiaPackage).
# NixOS's hardware.nvidia module still does the work (userspace, firmware, GL/Vulkan ICDs,
# nvidia-smi); this adds what differs for nvidia_rs:
#  - stock module names (nvidia, nvidia_uvm, nvidia_modeset, nvidia_drm) resolve to nvidia_rs,
#    which never autoloads. Only nvidia_rs is loaded: nvidia_rs_modeset and nvidia_rs_drm are
#    installed, but load only when asked for by name
#  - those stock names dropped from the initrd module lists, where nothing provides them
#  - nvidia_rs parameters: GPUs to own, GSP-RM boot path and ABI, reported driver version, and the
#    /sys/module/nvidia_uvm name CUDA checks (nvidia_rs presents /sys/module/nvidia itself)
#  - the nvidia_rs nodes on the /dev/nvidia* paths libcuda and NVML open: tools/bind_dev_nodes.sh,
#    as install.sh's nvdriver-devnodes.service runs it, but for one node at a time and for as long
#    as that node exists, with the stock driver's NVreg_DeviceFile* parameters applied to the nodes
#    (none with NVreg_ModifyDeviceFiles=0, as with the stock driver)
#  - install.sh's /dev/char/195:* links (#178), and with nvidia-container-toolkit a read-only
#    /dev/char in the CDI spec (#159): NVML resolves the misc-major nodes through /dev/char. The
#    host's links name the raw nvidia-rs-* nodes, which a container does not get, so the
#    container's /dev/char is /run/nvdriver/char, whose links name the stock paths the spec lists
#  - the selected userspace's GSP firmware whatever hardware.nvidia.gsp.enable says, and the
#    GV100/Maxwell/Pascal firmware packs install.sh extracts from the 580.178.04 installer
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hardware.nvidia;
  nv = cfg.package.nvdriver or null;
  active = cfg.enabled && nv != null;
  toolkit = config.hardware.nvidia-container-toolkit.enable;

  # tools/bind_dev_nodes.sh, which bash runs as is (as install.sh installs it)
  bindDevNodes = pkgs.writeShellApplication {
    name = "nvdriver-bind-dev-nodes";
    runtimeInputs = [pkgs.coreutils pkgs.util-linux pkgs.gnugrep pkgs.gawk config.systemd.package];
    text = ''exec ${pkgs.runtimeShell} ${../tools/bind_dev_nodes.sh} "$@"'';
  };

  # One nvidia_rs node, named by its sysfs path (the nvdriver-bind@ instance): bind or unbind its
  # stock path, keep its link in the container /dev/char, and have the CDI spec refreshed.
  bindNode = pkgs.writeShellApplication {
    name = "nvdriver-bind-node";
    runtimeInputs = [pkgs.coreutils pkgs.util-linux bindDevNodes config.systemd.package];
    text = ''
      action=$1
      node=''${2##*/}
      case "$node" in
        nvidia-rs-rmapi-ctl)
          alias=nvidiactl
          char=195:255
          ;;
        nvidia-rs-uvm)
          alias=nvidia-uvm
          char=504:0
          ;;
        nvidia-rs-rmapi-gpu[0-9]*)
          alias=nvidia''${node#nvidia-rs-rmapi-gpu}
          char=195:''${node#nvidia-rs-rmapi-gpu}
          ;;
        *)
          echo "nvdriver-bind-node: not an nvdriver node: $node" >&2
          exit 2
          ;;
      esac
      # the claim of this start, which its stop alone reads
      claim="/run/nvdriver/claim/$char.''${INVOCATION_ID:-}"
      ${lib.optionalString toolkit ''
        # the toolkit regenerates its CDI spec on the `nvidia` module's udev event, which nvidia_rs
        # never sends: ask for that on every exit, a run systemd cuts short included; not during
        # shutdown, which refuses the start. A refusal leaves the node bound: failing here would
        # unbind it (ExecStopPost)
        # shellcheck disable=SC2329 # run only by the EXIT trap
        refresh_cdi() {
          if [ "$(systemctl is-system-running || true)" != stopping ]; then
            systemctl --no-block restart nvdriver-cdi-refresh.service ||
              echo "nvdriver-bind-node: CDI spec not refreshed for $node" >&2
          fi
        }
        trap refresh_cdi EXIT
        # bash runs the EXIT trap for a signal only through an exit
        trap 'exit 143' TERM
      ''}
      if [ "$action" = bind ]; then
        # nvidia_rs publishes a node before it takes major 195 and, with compat_chardev_major=1,
        # before the kernel makes the stock-named node (a GPU's can follow after loading): wait for
        # both, so the stock path is neither bound to the raw node nor made here while udev sets up
        # the kernel's
        while [ "$(cat /sys/module/nvidia_rs/initstate 2>/dev/null || true)" = coming ]; do
          sleep 0.2
        done
        if [ -d /sys/class/nvidia-rs-compat ] && [ "$alias" != nvidia-uvm ] &&
          ! udevadm wait --timeout=10 "/sys/class/nvidia-rs-compat/$alias"; then
          # the kernel's node is there with the kernel's mode, which udev has not replaced yet
          if [ -e "/sys/class/nvidia-rs-compat/$alias" ]; then
            echo "nvdriver-bind-node: udev has not set up the stock-named device for $alias" >&2
            exit 1
          fi
          echo "nvdriver-bind-node: no stock-named device for $alias" >&2
        fi
      fi
      mkdir -p /run/nvdriver/char /run/nvdriver/claim
      # one node at a time; the script takes a lock of its own inside this one, on another file
      # (tools/bind_dev_nodes.sh says why)
      exec 9>/run/nvdriver/lock
      flock 9
      status=0
      case "$action" in
        bind)
          # the script creates the claim before it keeps or changes the stock path
          NV_RS_BIND_CLAIM=$claim nvdriver-bind-dev-nodes --bind --only "$alias" || status=$?
          if [ "$status" -eq 0 ]; then
            # the container's /dev/char (the CDI mount below) links to the stock path the CDI spec
            # injects; the host's /dev/char links name the raw node, which the spec leaves out
            ln -sfn "/dev/$alias" "/run/nvdriver/char/$char"
          fi
          ;;
        unbind)
          # ExecStopPost= also runs after a start that failed, was refused or was killed. Without this
          # start's claim, the unit has not kept or changed the stock path since that start, which can
          # be what a run by hand or another caller made of it, and it stays so. Containers find the
          # stock path through the link (above) whoever made it: it is there while the path opens
          # this node, and stays while the path is some other device
          if [ ! -e "$claim" ]; then
            echo "nvdriver-bind-node: the start did not claim the stock path; leaving $alias as it is" >&2
            if nvdriver-bind-dev-nodes --live --only "$alias"; then
              ln -sfn "/dev/$alias" "/run/nvdriver/char/$char"
            elif [ ! -c "/dev/$alias" ]; then
              rm -f "/run/nvdriver/char/$char"
            fi
            exit 0
          fi
          # the script removes /dev/nvidia-caps unless the other of the control and UVM aliases is
          # still live (its stock path opens its nvidia_rs node's device). It leaves a major-195 node
          # it made with no access until the next bind, so an old GPU's settings cannot reach a new
          # one at its minor, and that node is not live; it removes one that udev could open again
          # or that it cannot close. It leaves a mount on the stock path that is not a bind of this
          # node. A unit whose unbind fails (its bind is busy, or covered by another mount) keeps its
          # link as it is. After an unbind that succeeds, the link stays only while the stock path is
          # still live (a /dev/nvidiactl the kernel made with compat_chardev_major=1, which the
          # script does not close)
          NV_RS_UNBIND_CLOSE_NODES=1 nvdriver-bind-dev-nodes --unbind --only "$alias" || status=$?
          rm -f "$claim"
          if [ "$status" -eq 0 ]; then
            if nvdriver-bind-dev-nodes --live --only "$alias"; then
              ln -sfn "/dev/$alias" "/run/nvdriver/char/$char"
            else
              rm -f "/run/nvdriver/char/$char"
            fi
          fi
          ;;
        *)
          echo "nvdriver-bind-node: bind or unbind, not $action" >&2
          exit 2
          ;;
      esac
      exit "$status"
    '';
  };

  # the kernel reads - and _ alike in a parameter's name
  paramName = lib.replaceStrings ["-"] ["_"];
  # names that differ only in - and _, which the kernel reads as one parameter set twice
  clashingStockParams =
    lib.concatLists (lib.filter (names: lib.length names > 1)
      (lib.attrValues (lib.groupBy paramName (lib.attrNames (cfg.moduleParams.nvidia or {})))));
  # The stock driver's device-file parameters, which nvidia-modprobe applies to the stock nodes
  # NixOS creates. nvidia_rs takes them too, but only for the mode it creates its nodes with (0600
  # while an owner or group is set), so they also become a udev rule for those nodes, which the
  # stock paths follow: a bind mount is the node itself, and bind_dev_nodes.sh gives the major-195
  # nodes it creates the node's mode and owner. With compat_chardev_major=1, nvidia_rs creates the
  # major-195 nodes itself, and the rule names them.
  stockParams = lib.mapAttrs' (name: lib.nameValuePair (paramName name)) (cfg.moduleParams.nvidia or {});
  # the value the kernel reads: nixpkgs writes "name=value" as is, and the kernel drops one pair of
  # double quotes around the value
  stockValue = name: let
    v = stockParams.${name};
    quoted =
      if lib.isString v
      then builtins.match "\"([^\"]*)\"" v
      else null;
  in
    if quoted != null
    then lib.head quoted
    else toString v;
  # read as the stock module reads it (kstrtouint, base 0): one optional "+", then 0x... hex,
  # 0... octal, else decimal, of at most 32 bits
  cUInt = name: let
    v = stockParams.${name};
    s = lib.removePrefix "+" (lib.toLower (stockValue name));
    n =
      if lib.isInt v
      then v
      else if builtins.match "0x[0-9a-f]+|0[0-7]*|[1-9][0-9]*" s == null
      then throw "hardware.nvidia.moduleParams.nvidia.${name}: \"${toString v}\" is not an unsigned integer"
      else
        (builtins.fromTOML "v = ${
          if lib.hasPrefix "0" s && !lib.hasPrefix "0x" s
          then "0o${s}"
          else s
        }").v;
  in
    if n < 0 || n > 4294967295
    then throw "hardware.nvidia.moduleParams.nvidia.${name}: ${toString v} is not a 32-bit unsigned integer"
    else n;
  # With NVreg_ModifyDeviceFiles=0 (it is 1 unless set), nvidia-modprobe applies none of them and
  # leaves the device files as they are. The rule is then left out, and the nodes keep nvidia_rs's
  # 0666 root:root or what the host's own rules set.
  modifyDeviceFiles = !(stockParams ? NVreg_ModifyDeviceFiles) || cUInt "NVreg_ModifyDeviceFiles" != 0;
  # the parameters that are set and applied, by their udev key
  deviceFileParams = lib.filterAttrs (_: name: modifyDeviceFiles && stockParams ? ${name}) {
    OWNER = "NVreg_DeviceFileUID";
    GROUP = "NVreg_DeviceFileGID";
    MODE = "NVreg_DeviceFileMode";
  };
  # their udev assignments, "" for none
  deviceFileRules = lib.concatStringsSep ", " (lib.mapAttrsToList (key: name: let
      n = cUInt name;
    in
      if key == "MODE"
      then "MODE=\"0${lib.concatMapStrings toString (lib.toBaseDigits 8 n)}\""
      else "${key}=\"${toString n}\"")
    deviceFileParams);
  # nixpkgs writes moduleParams.nvidia as "options nvidia" lines too, so only values it lacks count
  untranslatedDeviceFileParams = let
    permission = builtins.match "(NVreg_ModifyDeviceFiles|NVreg_DeviceFile(UID|GID|Mode))=(.*)";
    # kmod drops each backslash and keeps the character after it, unless that is a newline, which
    # goes too: a line continued inside a name joins the name
    kmodText = text:
      lib.concatMapStrings (part:
        if lib.isList part
        then
          (
            if lib.head part == "\n"
            then ""
            else lib.head part
          )
        else part) (builtins.split "\\\\(.|\n)" text);
    # the kernel drops the quotes around a whole parameter or its value
    unquote = p: let
      kv = builtins.match "([^=]*)(=.*)?" (builtins.replaceStrings ["\""] [""] p);
    in "${paramName (lib.elemAt kv 0)}${toString (lib.elemAt kv 1)}";
    # the kernel splits the options at blanks outside double quotes
    modprobe = lib.concatMap (line: let
      w = map lib.head (lib.filter lib.isList (builtins.split "(([^[:space:]\"]|\"[^\"]*(\"|$))+)" line));
    in
      if lib.length w > 2 && lib.elemAt w 0 == "options" && lib.elemAt w 1 == "nvidia"
      then map unquote (lib.drop 2 w)
      else []) (lib.splitString "\n" (kmodText config.boot.extraModprobeConfig));
    cmdline = map (lib.removePrefix "nvidia.") (lib.filter (lib.hasPrefix "nvidia.") (map unquote config.boot.kernelParams));
  in
    lib.filter (p: let
      m = permission p;
      name = lib.elemAt m 0;
    in
      m != null && !(stockParams ? ${name} && stockValue name == lib.elemAt m 2)) (modprobe ++ cmdline);

  # the modules nixpkgs' NVIDIA open/mod packages ship and nvdriver's replace; modprobe treats
  # - and _ alike, so both spellings
  stockModules = lib.unique (lib.concatMap (m: [m (lib.replaceStrings ["_"] ["-"] m)]) [
    "nvidia"
    "nvidia_uvm"
    "nvidia_modeset"
    "nvidia_drm"
    "nvidia_peermem"
  ]);

  # a string is one argument to modprobe and the kernel only in double quotes, which neither can escape
  renderValue = v:
    if lib.isBool v
    then
      (
        if v
        then "1"
        else "0"
      )
    else if lib.isString v
    then "\"${v}\""
    else toString v;
  unquotableParams =
    lib.attrNames (lib.filterAttrs (_: v: lib.isString v && builtins.match "[^\"\\\n]*" v == null)
      config.hardware.nvdriver.moduleParams);
in {
  options.hardware.nvdriver.moduleParams = lib.mkOption {
    type = lib.types.attrsOf (lib.types.oneOf [lib.types.bool lib.types.int lib.types.str]);
    default = {};
    example = {
      pci_target = "0000:01:00.0";
      v100_hbm_ndiv = 0;
    };
    description = ''
      Parameters for nvidia_rs (README, "Install & Useful Module Options"), on top of the defaults
      set when hardware.nvidia.package is an nvdriver package: pci_target = "*",
      runtime_engines = 1, uvm_sysfs_compat = 1, gsp_abi / ga10x_gsp / driver_version matching
      the userspace, and the NVreg_DeviceFile{UID,GID,Mode} values hardware.nvidia.moduleParams.nvidia
      sets and applies. The stock hardware.nvidia.moduleParams only accepts NVIDIA's module names,
      and modprobe applies `options nvidia ...` only when the module is loaded under that alias, so
      these go here.
    '';
  };

  config = lib.mkIf active {
    warnings = lib.optional config.hardware.nvidia.powerManagement.enable ''
      hardware.nvidia.powerManagement.enable: nvidia_rs has no NVreg_PreserveVideoMemoryAllocations
      and no /proc/driver/nvidia/suspend. The nvidia-suspend, nvidia-hibernate and nvidia-resume units,
      installed while kernelSuspendNotifier is off, do nothing, and with the notifier on or off no
      video memory is saved the way the stock driver saves it.
    '';

    assertions = [
      {
        assertion = unquotableParams == [];
        message = "hardware.nvdriver.moduleParams: ${lib.concatStringsSep " and " unquotableParams} hold a double quote, a backslash or a newline, which modprobe and the kernel cannot pass on.";
      }
      {
        assertion = clashingStockParams == [];
        message = "hardware.nvidia.moduleParams.nvidia sets ${lib.concatStringsSep " and " clashingStockParams}, which the kernel reads as one parameter.";
      }
      {
        assertion = untranslatedDeviceFileParams == [];
        message = ''
          nvdriver applies NVreg_ModifyDeviceFiles and NVreg_DeviceFile{UID,GID,Mode} only from
          hardware.nvidia.moduleParams.nvidia. Set ${lib.concatStringsSep " " untranslatedDeviceFileParams} there,
          not in boot.extraModprobeConfig or boot.kernelParams.'';
      }
    ];

    hardware.nvdriver.moduleParams =
      lib.mapAttrs (_: lib.mkDefault) {
        # every NVIDIA display-class device; a BDF list ("0000:01:00.0,...") leaves the rest alone
        pci_target = "*";
        # boot the engines at first open and keep them for RM API / UVM clients (README Quick Start).
        # It also has nvidia_rs claim major 195 and present /sys/module/nvidia
        runtime_engines = true;
        # /sys/module/nvidia_uvm too: CUDA checks its initstate before it opens /dev/nvidia-uvm, and
        # its fallback, the setuid nvidia-modprobe, is not on NixOS (install.sh's standalone default, #967)
        uvm_sysfs_compat = true;
        gsp_abi = nv.gspAbi;
        # the GSP-RM boot path on Turing..Blackwell: ga10x*.rs (580.178.04 only) or gsp_bringup's
        ga10x_gsp = nv.ga10xGsp;
        driver_version = nv.driverVersion;
      }
      # a new node then gives no one access the udev rule below does not, before the rule applies
      // lib.mapAttrs' (_: name: lib.nameValuePair name (lib.mkDefault (cUInt name))) deviceFileParams;

    boot = {
      # nvidia_rs has no PCI aliases, so nothing would load it on its own
      kernelModules = ["nvidia_rs"];
      extraModprobeConfig = lib.concatStringsSep "\n" [
        "alias nvidia nvidia_rs"
        # UVM is built into nvidia_rs (/dev/nvidia-rs-uvm)
        "alias nvidia_uvm nvidia_rs"
        # the stock module loads these with services.xserver.enable; keep them to nvidia_rs, as
        # install.sh does on a host without an NVIDIA display controller, rather than loading
        # nvidia_rs_modeset / nvidia_rs_drm
        "alias nvidia_modeset nvidia_rs"
        "alias nvidia_drm nvidia_rs"
        "options nvidia_rs ${lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "${k}=${renderValue v}") config.hardware.nvdriver.moduleParams)}"
      ];
      # Stock names an early-KMS setup lists for the initrd (or a specialisation inherits from the
      # stock host config) have no .ko here, and the initrd's module closure is resolved without
      # the aliases above, so it would fail to build. nvidia_rs loads in stage 2 instead.
      initrd = let
        off = lib.genAttrs stockModules (_: lib.mkForce false);
      in {
        kernelModules = off;
        availableKernelModules = off;
      };
    };

    # The stock module installs the GSP firmware only with hardware.nvidia.gsp.enable, but nvidia_rs
    # boots GSP-RM on Turing and newer whatever that says. Next to it, nvidia-rs/580.178.04/*.fw.
    hardware.firmware = [nv.firmware] ++ lib.optional (cfg.package ? firmware) cfg.package.firmware;

    services.udev.extraRules =
      ''
        # each node's nvdriver-bind@ instance, named after the node's sysfs path and bound to it
        SUBSYSTEM=="misc", KERNEL=="nvidia-rs-rmapi-ctl|nvidia-rs-rmapi-gpu[0-9]*|nvidia-rs-uvm", TAG+="systemd", ENV{SYSTEMD_WANTS}+="nvdriver-bind@.service"
        # the char-major-195 names NVML looks the nodes up by (install.sh, #178)
        SUBSYSTEM=="misc", KERNEL=="nvidia-rs-rmapi-ctl", SYMLINK+="char/195:255"
        SUBSYSTEM=="misc", KERNEL=="nvidia-rs-rmapi-gpu[0-9]*", SYMLINK+="char/195:%n"
        SUBSYSTEM=="misc", KERNEL=="nvidia-rs-modeset", SYMLINK+="char/195:254"
        SUBSYSTEM=="misc", KERNEL=="nvidia-rs-uvm", SYMLINK+="char/504:0"
      ''
      + lib.optionalString (deviceFileRules != "") ''
        # hardware.nvidia.moduleParams.nvidia.NVreg_DeviceFile{UID,GID,Mode}
        # (nvidia_rs_modeset registers /dev/nvidia-modeset itself, next to /dev/nvidia-rs-modeset)
        SUBSYSTEM=="misc", KERNEL=="nvidia-rs-rmapi-ctl|nvidia-rs-rmapi-gpu[0-9]*|nvidia-rs-uvm|nvidia-rs-modeset|nvidia-modeset", ${deviceFileRules}
        # with compat_chardev_major=1, nvidia_rs registers /dev/nvidiactl and /dev/nvidiaN itself
        SUBSYSTEM=="nvidia-rs-compat", KERNEL=="nvidiactl|nvidia[0-9]*", ${deviceFileRules}
      '';

    # NVML in a container resolves the nodes through /dev/char, which a container's own /dev lacks
    # (#159). The host's /dev/char links are relative to the raw nvidia-rs-* nodes, which the spec
    # does not list, so they would dangle; nvdriver-bind-node keeps links to the stock paths in
    # /run/nvdriver/char, and that is what containers get
    systemd.tmpfiles.rules = lib.mkIf toolkit [
      "d /run/nvdriver/char 0755 root root -"
    ];
    hardware.nvidia-container-toolkit.mounts = lib.mkIf toolkit [
      {
        hostPath = "/run/nvdriver/char";
        containerPath = "/dev/char";
        mountOptions = ["ro" "nosuid" "rbind"];
      }
    ];

    # Each bind and unbind refreshes the CDI spec. Restarting the generator would restart what
    # requires it (docker.service, podman.service), so this unit runs the generator's script into a
    # directory of its own and moves the spec into /run/cdi once the script has succeeded: a failed
    # run leaves the last spec. Nothing requires it. With several GPUs it starts more often than
    # systemd's default of five starts in ten seconds allows, and the last start after a burst has
    # to run.
    systemd.services.nvdriver-cdi-refresh = lib.mkIf toolkit {
      description = "Refresh the NVIDIA CDI spec after an nvdriver bind or unbind";
      after = ["nvidia-container-toolkit-cdi-generator.service"];
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        # a generator stuck on NVML; a run cut off publishes nothing (ExecStartPost)
        TimeoutStartSec = "2min";
        RuntimeDirectory = "nvdriver/cdi-refresh";
        inherit (config.systemd.services.nvidia-container-toolkit-cdi-generator.serviceConfig) ExecStart;
        ExecStartPost = [
          "${pkgs.coreutils}/bin/mkdir -p /run/cdi"
          "${pkgs.coreutils}/bin/mv -f /run/nvdriver/cdi-refresh/nvidia-container-toolkit.json /run/cdi/nvidia-container-toolkit.json"
        ];
      };
    };

    # One instance per node, so a GPU node that appears while another is being bound is not missed.
    # The instance is the node's sysfs path (udev's SYSTEMD_WANTS above), and the unit is bound to
    # the node: it binds the stock path when the node appears, and unbinds it when the node goes
    # away, when the unit is stopped, or after a bind that failed part way.
    systemd.services."nvdriver-bind@" = {
      description = "Bind nvidia_rs node %f onto its NVIDIA device path";
      bindsTo = ["%i.device"];
      after = ["%i.device"];
      # a rebuild would otherwise unbind and rebind every node under running CUDA clients; a changed
      # binding applies the next time the node appears
      restartIfChanged = false;
      # A start follows its node appearing, so a node that comes back a few times in a row (nvidia_rs
      # reloaded, a GPU unbound and bound again) would hit systemd's default limit of five starts in
      # ten seconds. A start the limit refuses leaves the stock path unbound while the node is there,
      # with nothing to start the unit again.
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # a node that never finishes loading, or a lock that is never let go; a start cut short
        # before it claims the stock path leaves it as it is (ExecStopPost)
        TimeoutStartSec = "5min";
        # the unbind waits for the lock without limit; a stuck holder must not hold up shutdown
        TimeoutStopSec = "5min";
        ExecStart = "${lib.getExe bindNode} bind %f";
        ExecStopPost = "${lib.getExe bindNode} unbind %f";
      };
    };
  };
}
