{
  description = "Atlas is a simple package cloner tool. It manages an isolated project.";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    nim2nix.url = "github:daylinmorgan/nim2nix";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      nim2nix,
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ nim2nix.overlays.default ];
        };
        source = ../..;
        versionLine = pkgs.lib.findFirst (pkgs.lib.hasPrefix "version = ") null (
          pkgs.lib.splitString "\n" (builtins.readFile (source + "/atlas.nimble"))
        );
        version = builtins.fromJSON (pkgs.lib.removePrefix "version = " versionLine);
      in
      {
        packages.default = pkgs.buildNimblePackage {
          pname = "atlas";
          inherit version;
          src = source;

          buildInputs = with pkgs; [
            openssl
          ];

          nativeBuildInputs = with pkgs; [
            makeWrapper
            pkg-config
          ];

          nimbleLockFile = ./nimble.lock;
          nimbleDepsHash = "sha256-f+YwcZDaINXG3O8v877jjkM6RHYKc4nllJAv9nxplLw=";

          nimFlags = [
            "--define:release"
            "--opt:speed"
            "--define:lto"
            "--define:NimblePkgVersion=${version}"
          ];

          postInstall = ''
            if [ -e "$out/bin/atlasrun" ]; then
              mv "$out/bin/atlasrun" "$out/bin/atlas-run"
            fi
            wrapProgram "$out/bin/atlas" --suffix PATH : "${pkgs.lib.makeBinPath [ pkgs.git ]}"
          '';

          meta = with pkgs.lib; {
            description = "Atlas is a simple package cloner tool. It manages an isolated project.";
            platforms = platforms.unix;
            license = licenses.mit;
            mainProgram = "atlas";
          };

          doCheck = false;
        };

        checks.install = pkgs.runCommand "atlas-install-smoke-test" {
          nativeBuildInputs = [ pkgs.git ];
        } ''
          bash ${./smoke-test.sh} ${self.packages.${system}.default} ${version} ${pkgs.coreutils}/bin
          touch "$out"
        '';

        devShells.default = pkgs.mkShell {
          buildInputs =
            self.packages.${system}.default.buildInputs
            ++ (with pkgs; [
              git
              nim
              nimble
              pkg-config
            ]);
        };
      }
    );
}
