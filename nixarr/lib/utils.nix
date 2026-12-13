{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit
    (lib)
    concatMapStringsSep
    filter
    getExe
    isString
    mkOption
    pipe
    split
    toSentenceCase
    types
    ;

  inherit
    (pkgs)
    writeShellApplication
    ;

  # The nginx proxy for VPN-confined services listens on nixarr.vpn.proxyListenAddr, which is a bind address.
  # Map wildcards to the loopback of the same address family and bracket bare IPv6 literals.
  proxyClientHost = let
    addr = config.nixarr.vpn.proxyListenAddr;
  in
    if addr == "0.0.0.0" || addr == "*" || addr == ""
    then "127.0.0.1"
    else if addr == "::" || addr == "[::]"
    then "[::1]"
    else if lib.hasPrefix "[" addr && lib.hasSuffix "]" addr
    then addr
    else if lib.hasInfix ":" addr
    then "[${addr}]"
    else addr;

  # Address a root-namespace client uses to reach a service.
  # Without the proxy, the namespace veth is still reachable from the host.
  serviceProxyHost = service:
    if config.nixarr.${service}.vpn.enable or false
    then
      if config.nixarr.${service}.vpn.proxy.enable or false
      then proxyClientHost
      else config.vpnNamespaces.wg.namespaceAddress
    else "127.0.0.1";

  # URL for callers in the root namespace to reach a proxied *arr.
  mkArrProxyUrl = service: let
    port = config.nixarr.${service}.port;
    urlBase = config.services.${service}.settings.server.urlBase or "";
  in "http://${serviceProxyHost service}:${toString port}${urlBase}";

  # Public HTTPS vhost for a service running on the host outside of the VPN namespace.
  mkHttpsVhost = {
    port,
    domainName,
    acmeMail,
  }: {
    services.nginx = {
      enable = true;
      recommendedTlsSettings = true;
      recommendedOptimisation = true;
      recommendedGzipSettings = true;
      virtualHosts."${builtins.replaceStrings ["\n"] [""] domainName}" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          recommendedProxySettings = true;
          proxyWebsockets = true;
          proxyPass = "http://127.0.0.1:${toString port}";
        };
      };
    };
    security.acme = {
      acceptTerms = true;
      defaults.email = acmeMail;
    };
  };

  # systemd `ListenStream` value for the VPN proxy bind address.
  vpnProxyListenStream = port: let
    addr = config.nixarr.vpn.proxyListenAddr;
    portStr = toString port;
  in
    if addr == "" || addr == "*"
    then portStr
    else if addr == "0.0.0.0"
    then "0.0.0.0:${portStr}"
    else if addr == "::" || addr == "[::]"
    then "[::]:${portStr}"
    else if lib.hasPrefix "[" addr && lib.hasSuffix "]" addr
    then "${addr}:${portStr}"
    else if lib.hasInfix ":" addr
    then "[${addr}]:${portStr}"
    else "${addr}:${portStr}";

  # Expose a VPN-confined service's UI on the configured proxy address.
  mkVpnProxy = {
    name,
    port,
  }: let
    portStr = toString port;
  in {
    systemd = lib.mkIf (config.nixarr.vpn.proxyImpl == "socket-proxyd") {
      sockets."${name}-vpn" = {
        wantedBy = ["sockets.target"];
        listenStreams = [(vpnProxyListenStream port)];
        socketConfig.FreeBind = true;
      };
      services."${name}-vpn" = {
        description = "TCP relay for ${name} VPN UI";
        requires = ["${name}-vpn.socket"];
        after = ["network-online.target"];
        serviceConfig = {
          ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd 192.168.15.1:${portStr}";
          Restart = "on-failure";
          RestartSec = "5s";
        };
      };
    };
    services.nginx = lib.mkIf (config.nixarr.vpn.proxyImpl == "nginx") {
      enable = true;
      recommendedTlsSettings = true;
      recommendedOptimisation = true;
      recommendedGzipSettings = true;
      virtualHosts."127.0.0.1:${portStr}" = {
        listen = [
          {
            addr = config.nixarr.vpn.proxyListenAddr;
            port = port;
          }
        ];
        locations."/" = {
          recommendedProxySettings = true;
          proxyWebsockets = true;
          proxyPass = "http://192.168.15.1:${portStr}";
        };
      };
    };
  };

  # URL embedded into VPN-confined apps to reach a sibling in the same namespace.
  mkArrLocalUrl = service: let
    port = config.nixarr.${service}.port;
    urlBase = config.services.${service}.settings.server.urlBase or "";
  in "http://127.0.0.1:${toString port}${urlBase}";

  # Turns `sonarr` into `Sonarr` and `my-service` into `My-Service`.
  toKebabSentenceCase = str:
    pipe str [
      (split "-")
      (filter isString)
      (concatMapStringsSep "-" toSentenceCase)
    ];

  secretFileType = types.submodule {
    options = {
      secret = mkOption {
        type = types.pathWith {
          inStore = false; # Secret files should not be in the Nix store
          absolute = true;
        };
        description = ''
          Path to a file containing a secret value. Must be readable by the
          relevant service user or group!
        '';
      };
    };
  };

  arrCfgType = with types; attrsOf (oneOf [str bool int secretFileType (listOf int) (listOf str)]);

  # Use submodule merge semantics for the fields attribute of *arr config
  # options. This lets us provide partial defaults.
  arrFieldsType = types.submodule {freeformType = arrCfgType;};

  waitForService = {
    service,
    url,
    max-secs-per-attempt ? 5,
    secs-between-attempts ? 5,
  }:
    getExe (writeShellApplication {
      name = "wait-for-${service}";
      runtimeInputs = [pkgs.curl];
      text = ''
        while ! curl \
            --silent \
            --fail \
            --max-time ${toString max-secs-per-attempt} \
            --output /dev/null \
            '${url}'; do
          echo "Waiting for ${service} at '${url}'..."
          sleep ${toString secs-between-attempts}
        done
        echo "${service} is available at '${url}'"
      '';
    });

  waitForArrService = args:
    waitForService (args
      // {
        url = args.url or mkArrProxyUrl args.service;
      });

  arrDownloadClientConfigModule = service: let
    Service = toKebabSentenceCase service;
  in {
    freeformType = arrCfgType;
    options = {
      name = mkOption {
        type = types.str;
        description = ''
          The name ${Service} uses for this download client. Note that names
          must be unique among *all download clients*, *ignoring case*.
        '';
      };
      implementation = mkOption {
        type = types.str;
        description = ''
          The implementation name of the download client in ${Service}. This is
          used to find the default configuration when adding a new download
          client, and must match the existing download client's implementation
          name when overwriting an existing download client.
        '';
      };
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether the download client is enabled. Note that this option is
          merely copied by Nixarr to ${Service}; it doesn't control any Nixarr
          behavior.
        '';
      };
      fields = mkOption {
        type = arrCfgType;
        default = {};
        description = ''
          Fields to set on the configuration for a download client. Other
          configuration options are left unchanged from their defaults (for new
          download clients) or existing values (for overwritten download
          clients).

          In the schema, these are represented as an array of objects with
          `.name` and `.value` members. Each attribute in this config attrset
          will update the `.value` member of the `fields` item with a matching
          `.name`. For more details on each field, check the schema.
        '';
      };
    };
  };

  arrDownloadClientConfigType = service:
    types.submodule (arrDownloadClientConfigModule service);

  arrServiceNames = [
    "lidarr"
    "prowlarr"
    "radarr"
    "sonarr"
    "whisparr"
  ];
in {
  inherit
    arrCfgType
    arrDownloadClientConfigModule
    arrDownloadClientConfigType
    arrFieldsType
    arrServiceNames
    mkArrLocalUrl
    mkArrProxyUrl
    mkHttpsVhost
    proxyClientHost
    mkVpnProxy
    secretFileType
    serviceProxyHost
    toKebabSentenceCase
    vpnProxyListenStream
    waitForService
    waitForArrService
    ;
}
