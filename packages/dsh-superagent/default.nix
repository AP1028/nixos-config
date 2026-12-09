# dsh-superagent: research-prototype bundle for DeepSeek Harness.
#
# The upstream repository is a pnpm workspace; `pnpm build` (tsdown) produces
# lib/ from src/. The runtime tree is shipped as-is, including the installed
# node_modules: the bundle imports @deepseek-ai/cordis, @deepseek-ai/dsh-llm
# and @deepseek-ai/dsh-scope at runtime, exactly as the repository's checkout
# resolves them, and its own dependencies (proper-lockfile, zod) must resolve
# from the package root.
#
# Install the profile that loads it from modules/home/dsh.nix, and the
# desktop entry from packages/deepseek-harness.
{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchPnpmDeps,
  nodejs_24,
  pnpm_11,
  pnpmConfigHook,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "dsh-superagent";
  version = "0.1.0";

  src = fetchFromGitHub {
    owner = "deepseek-ai";
    repo = "dsh-superagent-prototype";
    rev = "8c32a9dc5d72c033816c6a8110b37f40cf94fba4";
    hash = "sha256-MMC8oFIT4jwEXgZdU+d9bYooAAEWngdMUySsjJsK5DY=";
  };

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_11;
    fetcherVersion = 4;
    hash = "sha256-hReVwxtdn71JFUWIZ7pVye8ggP/eIvWcP10Od1OIdL0=";
  };

  nativeBuildInputs = [nodejs_24 pnpm_11 pnpmConfigHook];

  postPatch = ''
    # Linux Node 22+ names its main thread, so the process comm is
    # "MainThread": accept it or the service script cannot find its process.
    substituteInPlace scripts/dsh-superagent \
      --replace-fail \
        "name in ('node', 'dsh') and serves(args, profile)" \
        "name in ('node', 'dsh', 'MainThread') and serves(args, profile)"
  '';

  buildPhase = ''
    runHook preBuild
    pnpm build
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out
    cp package.json cordis.patch.yml README.md LICENSE $out/
    cp -r lib locale prompts skills scripts $out/
    # The checkout installs the runtime dependencies beside the package; keep
    # the built tree self-contained so a profile can link $out directly.
    cp -a node_modules $out/node_modules

    runHook postInstall
  '';

  meta = {
    description = "Proactive agent bundle for DeepSeek Harness (research prototype)";
    homepage = "https://github.com/deepseek-ai/dsh-superagent-prototype";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
})
