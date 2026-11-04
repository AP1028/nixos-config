# MCP support stack for the bundled sakura_mcp plugin.
#
# sakura_mcp/requirements.txt pins mcp==2.2.0 and httpx2[socks]>=2,<3. Neither is
# in Nixpkgs (Nixpkgs' `mcp` is 1.x on the older httpx/httpcore), so the stack is
# packaged here from upstream pure-Python wheels; everything else it needs
# (pydantic 2.13, starlette 1.x, sse-starlette 3.x, opentelemetry-api, pyjwt,
# uvicorn, ...) comes from Nixpkgs and satisfies its version ranges.
#
# Bump the four wheels together with the plugin's requirements.txt.
{
  lib,
  fetchurl,
  python,
}:

let
  inherit (python.pkgs) buildPythonPackage;

  httpcore2 = buildPythonPackage {
    pname = "httpcore2";
    version = "2.16.0";
    format = "wheel";

    src = fetchurl {
      url = "https://files.pythonhosted.org/packages/af/c2/ce417c397afa5181f0e3c6ff01a4d01639414e1adef08730d97571297151/httpcore2-2.16.0-py3-none-any.whl";
      hash = "sha256-XENYMZ8mAtmErZMYLJ/uUWDyLp2nur3ahwpefE4tw08=";
    };

    # `anyio`/`h2`/`socksio`/`trio` are extras (asyncio/socks backends); `anyio`
    # itself is provided through httpx2 for the async transport.
    dependencies = [
      python.pkgs.h11
      python.pkgs.truststore
    ];

    doCheck = false;
    pythonImportsCheck = ["httpcore2"];

    meta = {
      description = "Minimal low-level HTTP client for httpx2";
      homepage = "https://github.com/pydantic/httpx2";
      license = lib.licenses.bsd3;
      platforms = lib.platforms.all;
    };
  };

  httpx2 = buildPythonPackage {
    pname = "httpx2";
    version = "2.16.0";
    format = "wheel";

    src = fetchurl {
      url = "https://files.pythonhosted.org/packages/7b/3d/2e4bc4fd1ef9770871669adb348d612a6e4786b303a23f9935b81c48dd60/httpx2-2.16.0-py3-none-any.whl";
      hash = "sha256-/SxdeQno2G/pLVMCDDEMoOTkMbg4wgfFdUubvwMI1Jo=";
    };

    dependencies = [
      python.pkgs.anyio
      httpcore2
      python.pkgs.idna
      python.pkgs.truststore
      python.pkgs.typing-extensions
    ];

    doCheck = false;
    pythonImportsCheck = ["httpx2"];

    meta = {
      description = "HTTP client used by the MCP SDK 2.x";
      homepage = "https://github.com/pydantic/httpx2";
      license = lib.licenses.bsd3;
      platforms = lib.platforms.all;
    };
  };

  mcpTypes = buildPythonPackage {
    pname = "mcp-types";
    version = "2.2.0";
    format = "wheel";

    src = fetchurl {
      url = "https://files.pythonhosted.org/packages/8f/d7/6ffba5d8cd5dd9b8a19478875c50e04945314ba5074e84d749283f27f62d/mcp_types-2.2.0-py3-none-any.whl";
      hash = "sha256-6kdrc+6GcJq1q8lFI4XtNswFkH5YI1ViLilFlcmgTxM=";
    };

    dependencies = [
      python.pkgs.pydantic
      python.pkgs.typing-extensions
    ];

    doCheck = false;
    pythonImportsCheck = ["mcp_types"];

    meta = {
      description = "Protocol types for the Model Context Protocol";
      homepage = "https://github.com/modelcontextprotocol/python-sdk";
      license = lib.licenses.mit;
      platforms = lib.platforms.all;
    };
  };

  mcp = buildPythonPackage {
    pname = "mcp";
    version = "2.2.0";
    format = "wheel";

    src = fetchurl {
      url = "https://files.pythonhosted.org/packages/1b/ff/8e7eade68b8a28f7da0ed1085544341b51f9c935dbf6b95c76b7edfea6a0/mcp-2.2.0-py3-none-any.whl";
      hash = "sha256-vemCWJRzoGCuFF40BumlMz/lOMlyKbqEH1p/kr4AT4E=";
    };

    # pyjwt's [crypto] extra (cryptography) and uvicorn are runtime requirements
    # of the JWT/auth and streamable-HTTP server modules.
    dependencies = [
      python.pkgs.anyio
      httpx2
      python.pkgs.jsonschema
      mcpTypes
      python.pkgs.opentelemetry-api
      python.pkgs.pydantic
      python.pkgs.pyjwt
      python.pkgs.cryptography
      python.pkgs.python-multipart
      python.pkgs.sse-starlette
      python.pkgs.starlette
      python.pkgs.typing-extensions
      python.pkgs.typing-inspection
      python.pkgs.uvicorn
    ];

    doCheck = false;
    pythonImportsCheck = [
      "mcp"
      "mcp.server"
    ];

    meta = {
      description = "Model Context Protocol SDK";
      homepage = "https://modelcontextprotocol.io";
      license = lib.licenses.mit;
      platforms = lib.platforms.all;
    };
  };
in {
  inherit
    httpcore2
    httpx2
    mcp
    mcpTypes
    ;
}
