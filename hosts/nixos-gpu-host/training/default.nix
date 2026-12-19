{
  config,
  lib,
  pkgs,
  ...
}: let
  user = config.local.username;
  home = "/home/${user}";
  image = "ghcr.io/weicj/vllm-2080ti-definitive:v0.3.5-post8";
  dockerCommon = lib.concatStringsSep " " [
    "--device nvidia.com/gpu=all"
    "--network host"
    "--ipc host"
    "--shm-size=8g"
    ''--user "$(id -u):$(id -g)"''
    "--workdir /training"
    "--env HOME=/training"
    "--env HF_HOME=/training/hf-cache"
    "--env HF_HUB_OFFLINE=1"
    "--env TRANSFORMERS_OFFLINE=1"
    "--env PYTHONUNBUFFERED=1"
    "--env PYTHONPATH=/training/scripts"
    ''--mount "type=bind,source=${home}/training,target=/training"''
    ''--mount "type=bind,source=${home}/models,target=${home}/models,readonly"''
  ];
in {
  systemd.tmpfiles.rules = [
    "d ${home}/training 0755 ${user} users -"
    "d ${home}/training/data 0755 ${user} users -"
    "d ${home}/training/scripts 0755 ${user} users -"
    "d ${home}/training/runs 0755 ${user} users -"
    "d ${home}/training/hf-cache 0755 ${user} users -"
  ];

  environment.systemPackages = [
    (pkgs.writeShellScriptBin "gpu-train" ''
      set -euo pipefail
      exec ${pkgs.docker}/bin/docker run --rm -i \
        ${dockerCommon} \
        --entrypoint python3 ${image} "$@"
    '')
    (pkgs.writeShellScriptBin "gpu-bash" ''
      set -euo pipefail
      exec ${pkgs.docker}/bin/docker run --rm -i \
        ${dockerCommon} \
        --entrypoint bash ${image} -lc "$*"
    '')
  ];
}
