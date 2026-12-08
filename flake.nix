{
  description = "HUSHRELAY local-first voice dictation";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      package = pkgs: self.packages.${pkgs.stdenv.hostPlatform.system}.hushrelay;
    in
    {
      packages = forSystems (
        pkgs:
        let
          hushrelay = pkgs.callPackage ./nix/package.nix { };
        in
        {
          inherit hushrelay;
          default = hushrelay;
        }
      );

      overlays.default = final: _prev: {
        hushrelay = final.callPackage ./nix/package.nix { };
      };

      nixosModules.hushrelay =
        { pkgs, ... }:
        {
          imports = [ ./nix/module.nix ];
          programs.hushrelay.package = nixpkgs.lib.mkDefault (package pkgs);
        };
      nixosModules.default = self.nixosModules.hushrelay;

      homeManagerModules.hushrelay =
        { pkgs, ... }:
        {
          imports = [ ./nix/hm-module.nix ];
          programs.hushrelay.package = nixpkgs.lib.mkDefault (package pkgs);
        };
      homeManagerModules.default = self.homeManagerModules.hushrelay;

      devShells = forSystems (pkgs: {
        default = (package pkgs).devShell;
      });
      checks = forSystems (pkgs: import ./nix/checks.nix { inherit self pkgs; });
      formatter = forSystems (pkgs: pkgs.nixfmt);
    };
}
