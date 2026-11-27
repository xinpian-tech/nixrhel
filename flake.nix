{
  description = "Nix-built RHEL-compatible userspace and launchers";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    {
      self,
      nixpkgs,
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [ "x86_64-linux" ];
    in
    {
      overlays.default = import ./overlay.nix { inherit nixpkgs; };

      legacyPackages = forAllSystems (
        system:
        import nixpkgs {
          inherit system;
          overlays = [ self.overlays.default ];
        }
      );

      packages = forAllSystems (
        system:
        let
          inherit (self.legacyPackages.${system}) nixrhel;
        in
        {
          inherit nixrhel;
          default = nixrhel;
        }
      );

      checks = forAllSystems (system: {
        launcher = import ./tests/launcher.nix {
          pkgs = self.legacyPackages.${system};
        };
        runtime = import ./tests/runtime.nix {
          pkgs = self.legacyPackages.${system};
        };
      });
    };
}
