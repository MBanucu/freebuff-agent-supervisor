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

      supdModule = import ./nix/module.nix { inherit self; };
    in
    {
      nixosModules = {
        default = supdModule;
        supd = supdModule;
      };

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

        # The npm launcher downloads a glibc client into $HOME and keeps it up
        # to date, so it cannot be patched into the store. This FHS environment
        # supplies the /lib64 loader and node the client expects, which is what
        # programs.nix-ld would otherwise do. /home, /etc and the caller's PATH
        # stay visible, so credentials and the agent's own tools work (#575).
        freebuff-fhs = pkgs.buildFHSEnv {
          name = "freebuff";
          targetPkgs = p: [ p.nodejs p.coreutils p.bashInteractive ];
          runScript = "${pkgs.writeShellScript "freebuff-fhs-run" ''
            launcher="''${FREEBUFF_LAUNCHER:-$HOME/.local/bin/freebuff}"
            if [ ! -x "$launcher" ]; then
              printf 'freebuff-fhs: no launcher at %s; install the npm package or set FREEBUFF_LAUNCHER\n' "$launcher" >&2
              exit 127
            fi
            exec "$launcher" "$@"
          ''}";
          meta.mainProgram = "freebuff";
        };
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

      checks = perSystem (pkgs: system:
        let
          supd = self.packages.${system}.supd;
          fakeFreebuff = pkgs.writeShellScriptBin "freebuff" "exit 0";
        in
        {
          supd = supd;
          freebuff-fhs = self.packages.${system}.freebuff-fhs;

          # The module is a user unit, so a fake client and a root are enough:
          # the test only proves the unit starts, that FREEBUFF_BIN is the one
          # configured, and that status answers over the socket (#575).
          nixos-module = pkgs.testers.nixosTest {
            name = "supd-nixos-module";
            nodes.machine = {
              imports = [ supdModule ];
              system.stateVersion = "26.05";

              users.users.alice = {
                isNormalUser = true;
                uid = 1000;
                home = "/home/alice";
              };
              systemd.tmpfiles.rules = [
                "d /home/alice/supd-root 0755 alice users -"
              ];
              environment.systemPackages = [ supd pkgs.curl pkgs.nftables ];
              environment.etc."supd-dashboard-auth".text = "alice:s3cret\n";

              services.supd = {
                enable = true;
                user = "alice";
                root = "/home/alice/supd-root";
                freebuff = "${fakeFreebuff}/bin/freebuff";

                dashboard = {
                  enable = true;
                  addr = "127.0.0.1:8766";
                  authFile = "/etc/supd-dashboard-auth";
                  openFirewall = true;
                };
              };
            };
            testScript = ''
              import json

              start_all()
              machine.wait_for_unit("multi-user.target")
              machine.wait_for_unit("supd.service", user="alice")
              machine.wait_for_file("/home/alice/supd-root/.supd.sock")

              # Lingering is what starts the user unit at boot rather than at
              # the first login.
              machine.succeed("test -e /var/lib/systemd/linger/alice")

              out = machine.succeed(
                  "su - alice -c '${supd}/bin/supd --root /home/alice/supd-root status --json'"
              )
              doc = json.loads(out)
              assert doc["pid"] > 0, doc
              assert doc["count"] == 0, doc
              assert doc["socket"] == "/home/alice/supd-root/.supd.sock", doc

              # FREEBUFF_BIN is the configured client, not an inherited one.
              machine.succeed(
                  f"grep -a -q 'FREEBUFF_BIN=${fakeFreebuff}/bin/freebuff' /proc/{doc['pid']}/environ"
              )

              # The dashboard is a second unit, after the daemon, and serves
              # its read-only page over the certificate it signs itself.
              machine.wait_for_unit("supd-dashboard.service", user="alice")
              machine.wait_for_open_port(8766)

              # authFile gates every route, the page included.
              status = machine.succeed(
                  "${pkgs.curl}/bin/curl -k -s -o /dev/null -w '%{http_code}' https://127.0.0.1:8766/"
              ).strip()
              assert status == "401", status
              machine.succeed(
                  "${pkgs.curl}/bin/curl -kfsS -u alice:s3cret https://127.0.0.1:8766/ > /dev/null"
              )

              # With the credentials, the terminal route is on: an unknown
              # session is a 404 from the route, not a 403 refusal.
              status = machine.succeed(
                  "${pkgs.curl}/bin/curl -k -s -o /dev/null -w '%{http_code}' https://127.0.0.1:8766/term?session=missing"
              ).strip()
              assert status == "401", status
              status = machine.succeed(
                  "${pkgs.curl}/bin/curl -k -s -u alice:s3cret -o /dev/null -w '%{http_code}' https://127.0.0.1:8766/term?session=missing"
              ).strip()
              assert status == "404", status

              # The session form is on too: an empty body reaches the route and
              # is refused for what it lacks (400), not for credentials (401)
              # and not because the dashboard is read-only (403).
              status = machine.succeed(
                  "${pkgs.curl}/bin/curl -k -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{}' https://127.0.0.1:8766/session"
              ).strip()
              assert status == "401", status
              status = machine.succeed(
                  "${pkgs.curl}/bin/curl -k -s -u alice:s3cret -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{}' https://127.0.0.1:8766/session"
              ).strip()
              assert status == "400", status

              # openFirewall put the configured port in the firewall rules.
              machine.succeed("nft list ruleset | grep -q 8766")
            '';
          };
        });
    };
}
