{
  description = "hugin - Image gallery frontend for munin";

  # Inputs are tack pins (.tack/pins.toml); `tack update` moves them. These
  # placeholders only let a plain flake `follows` them (see .tack).
  inputs = {
    empty = {
      url = "file+https://raw.githubusercontent.com/NixOS/nixpkgs/619c39f6eac5d1ed6b8f073a9414baf7034b2356/nixos/tests/empty-file";
      flake = false;
    };
    nixpkgs.follows = "empty";
    go.follows = "empty";
    flake-utils.follows = "empty";
  };

  outputs =
    { self, ... }@args:
    let
      inputs = (import ./.tack) {
        overrides = args.tackOverrides or { };
        flakeInputs = args;
      };
      inherit (inputs) nixpkgs flake-utils kranix;
      kn = kranix.lib;
      callApp = pkgs: kn.callGoApp pkgs inputs.go ./package.nix { };
    in
    {
      # Builds against the consumer's pkgs and exports only the app.
      overlays.default = final: _: { hugin = callApp final; };

      nixosModules.default = import ./module.nix callApp;
    }
    # eachDefaultSystem still lists x86_64-darwin, which nixpkgs 26.11 dropped:
    # evaluating any output for it throws.
    // flake-utils.lib.eachSystem [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ] (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        hugin = callApp pkgs;
        huginElm = hugin.frontend;

        common = {
          inherit pkgs;
          root = ./.;
          pname = "hugin";
          inherit (hugin) vendorHash;
          # go.dev's newest Go; nixpkgs lags it.
          goSource = inputs.go;
          package = hugin;

          # Formatting rides on kranix too: gofumpt + goimports -local
          # (derived from go.mod) + nixfmt, prettier for the web/doc files, and
          # elm-format for the .elm sources. fmtExts pulls "elm" into the
          # check's source — goFormat's src is fileset-filtered, so without it
          # the .elm files are absent and elm-format would format nothing while
          # the check still went green.
          prettier = true;
          fmtExts = [ "elm" ];
          treefmtExtra = {
            programs.elm-format.enable = true;
            # prettier 3.8 reads .editorconfig by default, and walks past the
            # repo root to find one. hugin has none of its own, so whatever
            # sits in a developer's home directory would silently restyle the
            # frontend — while the sandboxed formatting check, which has no
            # such file, disagrees. Pin it off so both see the same rules.
            settings.formatter.prettier.options = [ "--no-editorconfig" ];
          };
        };
        tools = kn.goDevTools common;

        devDeps = with pkgs; [
          # Go toolchain, on the pinned Go
          tools.go
          tools.gopls
          tools.golangci-lint
          tools.gofumpt

          # Elm/parcel toolchain
          elmPackages.elm
          elmPackages.elm-format
          elmPackages.elm-json
          elmPackages.elm-test-rs
          elm2nix
          sass
          yarn
          nodejs
          python3

          # Tooling
          git
          gnumake
          prek
          (kn.formatter common)
        ];
      in
      {
        # `nix develop`
        devShells.default = pkgs.mkShell {
          buildInputs = devDeps;
          # Never fetch a toolchain: a go.mod ahead of the pinned Go must be a
          # loud error, not a silent download from go.dev outside the store.
          shellHook = "export GOTOOLCHAIN=local";
        };

        # `nix build`
        packages = {
          inherit hugin huginElm;
          default = hugin;
        };

        # `nix run`. The meta passthrough is what makes `nix run` report a
        # description/mainProgram instead of the bare app path.
        apps =
          let
            app = flake-utils.lib.mkApp { drv = hugin; } // {
              inherit (hugin) meta;
            };
          in
          {
            hugin = app;
            default = app;
          };

        # `nix fmt`
        formatter = kn.formatter common;

        checks = {
          # Full Go+Elm build and the Go tests (incl. the dist/* embed).
          build = hugin;

          # elm-test-rs rather than the node elm-test: a single binary, no
          # node_modules, and it runs offline against the ELM_HOME that
          # fetchElmDeps populates (elm-srcs.nix carries the test-dependencies
          # from elm.json, so elm-explorations/test is vendored too).
          elm-test = pkgs.stdenv.mkDerivation {
            pname = "hugin-elm-test";
            inherit (hugin) version;
            # The frontend's source and pinned ELM_HOME.
            inherit (huginElm) src postUnpack postConfigure;

            nativeBuildInputs = with pkgs; [
              elmPackages.elm
              elmPackages.elm-test-rs
              nodejs # elm-test-rs compiles the suite to JS and runs it on node
            ];

            buildPhase = ''
              runHook preBuild
              # --offline: the sandbox has no network, and every package the
              # runner needs is already in ELM_HOME via fetchElmDeps.
              elm-test-rs --offline --compiler ${pkgs.elmPackages.elm}/bin/elm
              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall
              touch $out
              runHook postInstall
            '';
          };

          # golangci-lint type-checks main.go's //go:embed dist/*, so it needs
          # the frontend in place like the package's postPatch.
          golangci-lint = (kn.goLint common).overrideAttrs (old: {
            postPatch = (old.postPatch or "") + "cp -r ${huginElm} dist";
          });

          formatting = kn.goFormat common;

          # prek still runs the full hook set on `git commit`, but its hooks
          # come from remote repos and so cannot run in a sandbox. shellcheck
          # is the one hook doing analysis rather than formatting that no
          # other check covers, so it moves into the flake where garnix runs
          # it. Everything else prek does is either a formatter treefmt
          # already gates, or a local-only guard.
          shellcheck = pkgs.runCommand "hugin-shellcheck" { buildInputs = [ pkgs.shellcheck ]; } ''
            cd ${pkgs.nix-gitignore.gitignoreSource [ ] ./.}
            found=0
            while IFS= read -r script; do
              found=1
              echo "shellcheck $script"
              shellcheck "$script"
            done < <(find . -name '*.sh' -type f)

            if [ "$found" -eq 0 ]; then
              echo "no shell scripts found; the check would be vacuous" >&2
              exit 1
            fi

            touch $out
          '';
        }
        # NixOS module evaluation needs a Linux system.
        // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          module-eval = import ./module-eval.nix {
            inherit
              pkgs
              self
              nixpkgs
              system
              ;
          };
        };
      }
    );
}
