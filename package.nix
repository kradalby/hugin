# callPackage-style, so `.override { buildGoModule = …; }` swaps the Go.
{
  lib,
  buildGoModule,
  stdenv,
  nix-gitignore,
  fetchYarnDeps,
  yarnConfigHook,
  nodejs,
  elmPackages,
  sass,
  python3,
}:
let
  version = "0-unstable-2026-12-01";

  # The Elm/parcel frontend, built entirely in nix (no ad-hoc `npm run`).
  # yarn deps are vendored via fetchYarnDeps/yarnConfigHook (the standard
  # yarn v1 hooks; yarn2nix itself was removed from nixpkgs). Elm deps
  # via fetchElmDeps + the pinned elm-srcs.nix/registry.dat (elm2nix).
  frontend = stdenv.mkDerivation {
    pname = "huginElm";
    inherit version;
    # *.nix: read at eval time only, so editing the flake keeps the cache.
    src = nix-gitignore.gitignoreSource [ "Makefile" "go.mod" "go.sum" "*.go" "*.nix" ] ./.;

    yarnOfflineCache = fetchYarnDeps {
      yarnLock = ./yarn.lock;
      hash = "sha256-klwYP/s+490eepqm+d6miZgk+EIYa5khjCvc/GyFvTc=";
    };

    nativeBuildInputs = [
      yarnConfigHook
      nodejs
      elmPackages.elm
      sass
      python3
    ];

    postUnpack = ''
      export HOME="$TMP"
    '';

    # yarnConfigHook already installed node_modules by this point (it
    # runs as part of the default configurePhase's postConfigureHooks);
    # this fetches the pinned Elm packages into ELM_HOME so `elm make`
    # never touches the network.
    postConfigure = elmPackages.fetchElmDeps {
      elmVersion = "0.19.2";
      elmPackages = import ./elm-srcs.nix;
      registryDat = ./registry.dat;
    };

    buildPhase = ''
      runHook preBuild
      mkdir -p $out
      yarn --offline parcel build --log-level verbose --dist-dir $out src/index.html
      # Verbatim, unhashed copies for Views.Assets: Elm has no way to
      # learn parcel's content hashes, so it references these by a
      # stable path instead.
      cp -r src/images $out/images
      runHook postBuild
    '';

    dontInstall = true;
  };
in
buildGoModule {
  pname = "hugin";
  inherit version;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./go.mod
      ./go.sum
      ./testdata
      (lib.fileset.fileFilter (f: f.hasExt "go") ./.)
    ];
  };
  vendorHash = "sha256-/fd/k/FlMhTeFbXUyj0qoYLxuihfEkE59G2uB5ogrjQ=";

  # main.go's `//go:embed dist/*` needs the frontend in place.
  postPatch = "cp -r ${frontend} dist";

  passthru = { inherit frontend; };

  meta = {
    description = "Image gallery frontend for munin";
    homepage = "https://github.com/kradalby/hugin";
    license = lib.licenses.agpl3Only;
    mainProgram = "hugin";
  };
}
