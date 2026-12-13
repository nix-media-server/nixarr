{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.nixarr.sonarr;
  globals = config.util-nixarr.globals;
  defaultPort = 8989;
  nixarr = config.nixarr;
  nixarr-utils = import ../lib/utils.nix {inherit config lib pkgs;};
in {
  imports = [
    ./settings-sync
    (lib.mkRenamedOptionModule ["nixarr" "sonarr" "vpn" "configureNginx"] ["nixarr" "sonarr" "vpn" "proxy" "enable"])
  ];

  options.nixarr.sonarr = {
    enable = mkOption {
      type = types.bool;
      default = false;
      example = true;
      description = ''
        Whether or not to enable the Sonarr service.
      '';
    };

    package = mkPackageOption pkgs "sonarr" {};

    port = mkOption {
      type = types.port;
      default = defaultPort;
      description = "Port for Sonarr to use.";
    };

    stateDir = mkOption {
      type = types.path;
      default = "${nixarr.stateDir}/sonarr";
      defaultText = literalExpression ''"''${nixarr.stateDir}/sonarr"'';
      example = "/nixarr/.state/sonarr";
      description = ''
        The location of the state directory for the Sonarr service.

        > **Warning:** Setting this to any path, where the subpath is not
        > owned by root, will fail! For example:
        >
        > ```nix
        >   stateDir = /home/user/nixarr/.state/sonarr
        > ```
        >
        > Is not supported, because `/home/user` is owned by `user`.
      '';
    };

    openFirewall = mkOption {
      type = types.bool;
      default = false;
      example = true;
      description = "Open firewall for Sonarr";
    };

    vpn.enable = mkOption {
      type = types.bool;
      default = false;
      example = true;
      description = ''
        **Required options:** [`nixarr.vpn.enable`](#nixarr.vpn.enable)

        Route Sonarr traffic through the VPN.
      '';
    };

    vpn.proxy.enable = mkOption {
      type = types.bool;
      default = cfg.vpn.enable;
      example = false;
      description = ''
        **Required options:** [`nixarr.sonarr.vpn.enable`)(#nixarr.sonarr.vpn.enable)

        Expose this service on `nixarr.vpn.proxyListenAddr`, using the backend selected by `nixarr.vpn.proxyImpl`.
      '';
      defaultText = literalExpression "nixarr.sonarr.vpn.enable";
    };
  };

  config = mkIf (nixarr.enable && cfg.enable) (mkMerge [
    {
      assertions = [
        {
          assertion = cfg.vpn.enable -> nixarr.vpn.enable;
          message = ''
            The nixarr.sonarr.vpn.enable option requires the
            nixarr.vpn.enable option to be set, but it was not.
          '';
        }
        {
          assertion = cfg.vpn.proxy.enable -> cfg.vpn.enable;
          message = ''
            The nixarr.sonarr.vpn.proxy.enable option requires the
            nixarr.sonarr.vpn.enable option to be set, but it was not.
          '';
        }
      ];

      users = {
        groups.${globals.sonarr.group}.gid = globals.gids.${globals.sonarr.group};
        users.${globals.sonarr.user} = {
          isSystemUser = true;
          group = globals.sonarr.group;
          uid = globals.uids.${globals.sonarr.user};
        };
      };

      systemd.tmpfiles.rules = [
        "d '${cfg.stateDir}' 0700 ${globals.sonarr.user} root - -"
        "d '${nixarr.mediaDir}/library'        2775 ${globals.libraryOwner.user} ${globals.libraryOwner.group} - -"
        "d '${nixarr.mediaDir}/library/shows'  2775 ${globals.libraryOwner.user} ${globals.libraryOwner.group} - -"
      ];

      services.sonarr = {
        enable = cfg.enable;
        package = cfg.package;
        user = globals.sonarr.user;
        group = globals.sonarr.group;
        settings.server.port = cfg.port;
        openFirewall = cfg.openFirewall;
        dataDir = cfg.stateDir;
      };

      # Set UMask to 0002 so directories are created with group write permission (775)
      # This allows other services in the media group (like Jellyfin) to modify files
      systemd.services.sonarr.serviceConfig.UMask = lib.mkForce "0002";

      # Enable and specify VPN namespace to confine service in.
      systemd.services.sonarr.vpnConfinement = mkIf cfg.vpn.enable {
        enable = true;
        vpnNamespace = "wg";
      };

      # Port mappings
      vpnNamespaces.wg = mkIf cfg.vpn.enable {
        portMappings = [
          {
            from = cfg.port;
            to = cfg.port;
          }
        ];
      };
    }

    (mkIf cfg.vpn.proxy.enable (nixarr-utils.mkVpnProxy {
      name = "sonarr";
      port = cfg.port;
    }))
  ]);
}
