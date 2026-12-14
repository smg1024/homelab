{
  lib,
  stdenv,
  src,
  fetchurl,
  python313,
  uv,
  linkFarm,
  makeWrapper,
  autoPatchelfHook,
  zlib,
}: let
  # Resolve only runtime dependencies. uv verifies markers, versions and hashes offline.
  lock = builtins.fromTOML (builtins.readFile (src + "/backend/uv.lock"));
  packages = lib.listToAttrs (map (p: lib.nameValuePair p.name p) lock.package);
  root = packages.estate-tinder-api;
  dependencies = builtins.genericClosure {
    startSet = [{key = root.name;}];
    operator = item: let
      p = packages.${item.key};
      deps = (p.dependencies or []) ++ lib.concatMap (extra: p.optional-dependencies.${extra}) (item.extra or []);
    in
      map (d: {
        key = d.name;
        extra = d.extra or [];
      })
      deps;
  };
  platform =
    if stdenv.hostPlatform.isDarwin
    then "macosx_.*_(arm64|universal2)"
    else "manylinux.*_aarch64";
  wheelFor = p: let
    pattern = ".*-((py2[.])?py3-none-any|(cp313-cp313|cp3[0-9]+-abi3)-${platform})[.]whl";
    file =
      lib.findFirst (w: builtins.match pattern w.url != null)
      (throw "No Python 3.13 wheel for ${p.name} on ${stdenv.hostPlatform.system}")
      p.wheels;
  in {
    name = baseNameOf file.url;
    path = fetchurl {
      inherit (file) url;
      sha256 = lib.removePrefix "sha256:" file.hash;
    };
  };
  wheels =
    linkFarm "estate-tinder-wheels" (map (item: wheelFor packages.${item.key})
      (builtins.filter (item: item.key != root.name) dependencies));
in
  stdenv.mkDerivation {
    pname = "estate-tinder-backend";
    version = root.version;
    inherit src;
    nativeBuildInputs = [uv makeWrapper] ++ lib.optional stdenv.hostPlatform.isLinux autoPatchelfHook;
    buildInputs = lib.optionals stdenv.hostPlatform.isLinux [stdenv.cc.cc.lib zlib];
    dontBuild = true;
    installPhase = ''
      runHook preInstall
      mkdir -p "$out"/{backend,config,bin}
      cp -r backend/{estate_api,migrations,alembic.ini} "$out/backend/"
      cp config/collection-policy.json "$out/config/"
      cd backend
      export UV_OFFLINE=1 UV_NO_CACHE=1 UV_PYTHON_DOWNLOADS=never UV_PYTHON=${python313}/bin/python3
      uv export --locked --no-dev --no-emit-project --output-file requirements.txt >/dev/null
      uv pip install --no-index --find-links ${wheels} --only-binary :all: --require-hashes \
        --target "$out/lib" -r requirements.txt
      makeWrapper "$UV_PYTHON" "$out/bin/estate-tinder" \
        --set PYTHONPATH "$out/lib:$out/backend" --set PYTHONNOUSERSITE 1 \
        --set PYTHONDONTWRITEBYTECODE 1 --chdir "$out/backend" --add-flags "-m"
      runHook postInstall
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      "$out/bin/estate-tinder" alembic heads
      "$out/bin/estate-tinder" estate_api.collector --help
      PYTHONPATH="$out/lib:$out/backend" ${python313}/bin/python3 -B -c 'from estate_api.app import create_app'
    '';
    meta.platforms = ["aarch64-linux" "aarch64-darwin"];
  }
