{
  description = "gir: NixOS host configuration (Ubuntu → NixOS migration)";

  inputs = {
    # nixos-26.11 channel head, 2026-12-02 (issue nixos-26-11-upgrade; was 26.05
    # 7dcdd87). Pin the channel branch, not release-26.11, which is not necessarily
    # built. The full channel, not -small: the user's choice, 2026-12-03.
    nixpkgs.url = "github:NixOS/nixpkgs/ddb397fda8b255035d717e1d2b9170f57a8edfc7";
  };

  outputs = { self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      testPkgs = import nixpkgs { inherit system; };
    in
    {
      nixosConfigurations.gir = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          ./hosts/gir/configuration.nix
          ./hosts/gir/k3s-guard.nix
        ];
      };

      # Ticket 13: these gate Window B. etcd is skipped on purpose: it exercises
      # clusterInit, which gir must never set.
      checks.${system} = {
        k3s-single-node = testPkgs.nixosTests.k3s.single-node.k3s_1_36;
        k3s-configuration = testPkgs.nixosTests.k3s.configuration.k3s_1_36;
      };
    };
}
