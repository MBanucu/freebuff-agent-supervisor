# NixOS module for supd (#575). The daemon is a user unit: it needs the user's
# tmux server, the client's credentials in $HOME and the same files the
# sessions work in. ConditionUser keeps the unit idle for every other account,
# and lingering starts it at boot instead of at the first login.
{ self }:
{ config, lib, pkgs, ... }:

let
  cfg = config.services.supd;
  inherit (lib) mkEnableOption mkIf mkOption types;
  system = pkgs.stdenv.hostPlatform.system;

  # The npm launcher downloads a glibc client into $HOME, so the FHS wrapper,
  # not a patched store copy, is what runs without programs.nix-ld.
  defaultFreebuff = "${self.packages.${system}.freebuff-fhs}/bin/freebuff";
in
{
  options.services.supd = {
    enable = mkEnableOption "the supd daemon that owns Freebuff sessions";

    package = mkOption {
      type = types.package;
      default = self.packages.${system}.supd;
      defaultText = lib.literalExpression "self.packages.\${system}.supd";
      description = "The supd package to run.";
    };

    user = mkOption {
      type = types.str;
      example = "alice";
      description = ''
        The account the daemon runs as. It must be a declared user: supd needs
        that account's tmux server, `~/.config/manicode` credentials and files.
      '';
    };

    root = mkOption {
      type = types.str;
      example = "/home/alice/projects/freebuff-agent-supervisor";
      description = "The root supd keeps its state in and resolves sessions from.";
    };

    freebuff = mkOption {
      type = types.str;
      default = defaultFreebuff;
      defaultText = lib.literalExpression "self.packages.\${system}.freebuff-fhs + \"/bin/freebuff\"";
      description = ''
        The client the daemon launches, exported as `FREEBUFF_BIN`. The default
        is the flake's FHS wrapper, which runs the npm launcher and the glibc
        client it downloads without `programs.nix-ld`.
      '';
    };

    tmux = mkOption {
      type = types.str;
      default = "${pkgs.tmux}/bin/tmux";
      defaultText = lib.literalExpression "\${pkgs.tmux}/bin/tmux";
      description = "The tmux binary, exported as `FREEBUFF_TMUX`.";
    };

    maxSessions = mkOption {
      type = types.ints.unsigned;
      default = 0;
      description = "The account's concurrent-session limit; 0 leaves it unstated.";
    };

    launchGap = mkOption {
      type = types.ints.unsigned;
      default = 600;
      description = "Seconds between launches; 0 disables the launch gap.";
    };

    http = mkOption {
      type = types.str;
      default = "127.0.0.1:0";
      description = "The read-only HTTP listener; `off` disables it.";
    };

    socket = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "The Unix socket path; null keeps `.supd.sock` in the root.";
    };

    extraArgs = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Extra arguments appended to the daemon's command line.";
    };

    environment = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = "Extra environment variables for the daemon and the panes it starts.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion =
          builtins.hasAttr cfg.user config.users.users
          && config.users.users.${cfg.user}.uid != null;
        message = "services.supd.user must name a declared user with a uid.";
      }
    ];

    users.users.${cfg.user}.linger = lib.mkDefault true;

    systemd.user.services.supd = {
      description = "supd — one daemon for Freebuff sessions";
      wantedBy = [ "default.target" ];
      unitConfig = {
        ConditionUser = cfg.user;
        AssertPathExists = cfg.root;
      };
      serviceConfig = {
        Type = "simple";
        WorkingDirectory = cfg.root;
        ExecStart = "${cfg.package}/bin/supd " + lib.escapeShellArgs (
          [ "--root" cfg.root ]
          ++ lib.optionals (cfg.socket != null) [ "--socket" cfg.socket ]
          ++ [ "--max-sessions" (toString cfg.maxSessions) ]
          ++ [ "--launch-gap" (toString cfg.launchGap) ]
          ++ [ "--http" cfg.http ]
          ++ cfg.extraArgs
        );
        Restart = "on-failure";
        RestartSec = 5;
        # A stop ends the daemon, not the tmux server and the panes it forked
        # into the same cgroup.
        KillMode = "process";
      };
      environment = {
        FREEBUFF_BIN = cfg.freebuff;
        FREEBUFF_TMUX = cfg.tmux;
        # A user manager's PATH is not a login shell's, and a pane inherits
        # this one; carry the system and user profiles so the agent's tools are
        # on it, then the minimal default path the unit would otherwise have.
        PATH = lib.mkForce (lib.concatStringsSep ":" [
          "${config.system.path}/bin"
          "${config.users.users.${cfg.user}.home}/.nix-profile/bin"
          "/etc/profiles/per-user/${cfg.user}/bin"
          (lib.makeBinPath [
            pkgs.coreutils
            pkgs.findutils
            pkgs.gnugrep
            pkgs.gnused
            config.systemd.package
          ])
        ]);
      } // cfg.environment;
    };
  };
}
