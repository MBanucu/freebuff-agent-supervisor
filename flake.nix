{
  description = "supd — one daemon for every Freebuff session";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      eachSystem = nixpkgs.lib.genAttrs systems;
      perSystem = f: eachSystem (system: f nixpkgs.legacyPackages.${system} system);

      # The suite drives the real `start` path, which resolves the client
      # before the launch gate, so it needs a freebuff on PATH but never runs
      # one. The stub keeps that path honest on a host without the client,
      # exactly like the deviceless CI job's stub (#575).
      freebuffStub = pkgs: pkgs.writeShellScriptBin "freebuff" "exit 0";
    in
    {
      packages = perSystem (pkgs: system: {
        supd = pkgs.buildGoModule {
          pname = "supd";
          version = "unstable-${self.shortRev or "dirty"}";
          src = ./go;
          subPackages = [ "supd" ];
          vendorHash = null;
          env.CGO_ENABLED = "0";
          nativeCheckInputs = [ (freebuffStub pkgs) ];
          meta = {
            description = "One daemon that owns every Freebuff session";
            homepage = "https://github.com/MBanucu/freebuff-agent-supervisor";
            mainProgram = "supd";
          };
        };
        default = self.packages.${system}.supd;
      });

      devShells = perSystem (pkgs: _: {
        default = pkgs.mkShell {
          packages = [ pkgs.go pkgs.gcc pkgs.tmux pkgs.nodejs ];
          shellHook = ''
            # Shadow a real client only when the host has none: an operator who
            # installed Freebuff keeps it, and the suite still has one to
            # resolve.
            if ! command -v freebuff >/dev/null 2>&1; then
              export PATH="${freebuffStub pkgs}/bin:$PATH"
            fi
          '';
        };
      });

      checks = perSystem (pkgs: system: {
        supd = self.packages.${system}.supd;
      });
    };
}
