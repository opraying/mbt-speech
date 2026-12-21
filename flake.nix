{
  description = "mbt-speech — local speech recognition and dictation tools for MoonBit (native + js)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/ef34387ddd751e1ab8857adf4676492d32eb24ec";
    moonbit-overlay.url = "github:moonbit-community/moonbit-overlay/4f969ddebb79b1968167e29518a5a8bd0df57033";
  };

  outputs =
    { nixpkgs, moonbit-overlay, ... }:
    let
      systems = [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forEachSystem = nixpkgs.lib.genAttrs systems;
    in
    {
      devShells = forEachSystem (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfree = true;
          };
          moonbitVersion = "v1.0.0-rc2+ca74ebe6d+454d7df";
          moonbitToolchain = moonbit-overlay.packages.${system}.${moonbitVersion} or null;
        in
        {
          default = pkgs.mkShellNoCC {
            packages = [
              pkgs.git
              pkgs.python3
              pkgs.nodejs
              pkgs.curl
            ]
            ++ pkgs.lib.optionals (moonbitToolchain != null) [
              moonbitToolchain
            ];
            shellHook = ''
              echo "mbt-speech: moon=$(command -v moon || echo missing) node=$(command -v node || echo missing)"
            '';
          };
        }
      );
    };
}
