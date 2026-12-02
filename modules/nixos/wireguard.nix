{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.wireguard;
  inherit (config.my.secrets) has;

  ownClients = ../../hosts + "/${config.networking.hostName}/wireguard.json";

  privateKey = "wireguard/private_key";
  psk = name: "wireguard/psk/${name}";
  secretFile = name: config.sops.secrets.${name}.path;

  prefix = lib.removeSuffix ".0/24" cfg.subnet;
  # A client's IPv6 address ends as its IPv4 one does: 10.6.0.7 is <subnet6>::7.
  prefix6 = lib.removeSuffix "/64" cfg.subnet6;
  address6 = address: "${prefix6}${lib.last (lib.splitString "." address)}";
  hasIPv6 = cfg.subnet6 != null;
  peers = lib.filterAttrs (_: peer: peer.enable) cfg.peers;
  acceptLocalClients = lib.concatMapStrings (
    peer:
    "ip saddr ${peer.address} accept\n"
    + lib.optionalString hasIPv6 "ip6 saddr ${address6 peer.address} accept\n"
  ) (lib.filter (peer: peer.localNetwork) (lib.attrValues peers));
  jumpForOnLinkIPv6 = lib.optionalString cfg.localNetworkHasPublicIPv6 ''
    iifname "wg0" meta nfproto ipv6 rt ip6 nexthop != fe80::/10 jump local-network
  '';
  withoutPsk = lib.filter (name: !has (psk name)) (lib.attrNames peers);

  nameEachKey = pkgs.writeText "wg-peers.sed" (
    lib.concatLines (lib.mapAttrsToList (name: peer: "s|${peer.publicKey}|${name} (&)|") peers)
  );
  wgPeers = pkgs.writeShellApplication {
    name = "wg-peers";
    runtimeInputs = [
      pkgs.gnused
      pkgs.wireguard-tools
    ];
    text = ''
      if [ -t 1 ]; then export WG_COLOR_MODE=always; fi
      wg show wg0 | sed -f ${nameEachKey}
    '';
  };

  duplicates =
    values:
    lib.attrNames (lib.filterAttrs (_: same: lib.length same > 1) (lib.groupBy toString values));
  duplicateAddresses = duplicates (lib.mapAttrsToList (_: peer: peer.address) cfg.peers);
  duplicateKeys = duplicates (lib.mapAttrsToList (_: peer: peer.publicKey) cfg.peers);
  badNames = lib.filter (name: builtins.match "[A-Za-z0-9_.-]+" name == null) (
    lib.attrNames cfg.peers
  );
  clientAddresses = map (last: "${prefix}.${toString last}") (lib.range 2 254);
  outside = lib.filterAttrs (_: peer: !lib.elem peer.address clientAddresses) cfg.peers;
in
{
  imports = [
    ./post-switch.nix
    ./secrets.nix
  ];

  options.my.wireguard = {
    enable = lib.mkEnableOption ''
      a WireGuard server that routes its clients to the internet, those with
      `localNetwork` to the local network too, and none to one another. Its
      private key is
      `wireguard/private_key` in the sops file: without it nothing is started
      and no port is opened. Manage clients with `nix run .#wireguard-<host>`.
      On the server, `wg-peers` is `wg show wg0` with each client's name, for
      root'';

    port = lib.mkOption {
      type = lib.types.port;
      default = 51820;
      description = "UDP port the server listens on. Forward it on the router.";
    };

    subnet = lib.mkOption {
      type = lib.types.strMatching "[0-9]+\\.[0-9]+\\.[0-9]+\\.0/24";
      example = "10.6.0.0/24";
      description = "The VPN's network, a /24. The server is its first address.";
    };

    subnet6 = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "fd[0-9a-f]{2}(:[0-9a-f]{1,4}){0,3}::/64");
      default = null;
      example = "fd3a:91c4:7e02::/64";
      description = ''
        The VPN's IPv6 network, a /64 of private (unique local) addresses,
        or null for IPv4 only. The server is its `::1` and a client ends as
        its IPv4 address does. Clients reach the internet over IPv6 behind
        the server's own address, if the server has one.
      '';
    };

    localNetworkHasPublicIPv6 = lib.mkEnableOption ''
      counting every IPv6 address the server reaches without its router as
      the local network, for a local network with public IPv6 addresses.
      It needs a default route through a link-local address, as a router
      advertisement gives. The router has to keep the server out of the
      networks behind it'';

    peers = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            publicKey = lib.mkOption {
              type = lib.types.singleLineStr;
              description = "The client's public key.";
            };
            address = lib.mkOption {
              type = lib.types.str;
              example = "10.6.0.2";
              description = "The client's address, in `subnet`.";
            };
            enable = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether the client may connect.";
            };
            localNetwork = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = ''
                Whether the client reaches private addresses through the
                server: its local network. Without it the client reaches the
                internet only, so its DNS server has to be a public one.
              '';
            };
          };
        }
      );
      default = if builtins.pathExists ownClients then (lib.importJSON ownClients).peers else { };
      defaultText = lib.literalMD "the `peers` of `hosts/<hostname>/wireguard.json` of this repository, if there is one";
      description = ''
        The clients, by name. Each one that is enabled needs its preshared
        key, `wireguard/psk/<name>`, in the sops file: `wireguard-<host> add`
        writes it.
      '';
    };

    dns = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "1.1.1.1"
        "1.0.0.1"
      ];
      description = "DNS servers in the configuration `wireguard-<host> add` writes for a new client.";
    };

    allowedIPs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "0.0.0.0/0"
        "::/0"
      ];
      description = ''
        What a new client sends through the VPN, in the configuration
        `wireguard-<host> add` writes; the default is everything.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = badNames == [ ];
            message = "my.wireguard.peers: names take letters, digits, `_`, `.` and `-` only: ${toString badNames}";
          }
          {
            assertion = outside == { };
            message = "my.wireguard.peers: not a client address of ${cfg.subnet}: ${toString (lib.attrNames outside)}";
          }
          {
            assertion = duplicateAddresses == [ ] && duplicateKeys == [ ];
            message = "my.wireguard.peers: used by more than one client: ${
              toString (duplicateAddresses ++ duplicateKeys)
            }";
          }
        ];
      }

      (lib.mkIf (!has privateKey) {
        warnings = [ "my.wireguard: the sops file has no ${privateKey}, so the VPN is not started." ];
      })

      (lib.mkIf (has privateKey) {
        assertions = [
          {
            assertion = withoutPsk == [ ];
            message = ''
              my.wireguard: the sops file has no wireguard/psk/<name> for
              ${toString withoutPsk}. Disable the client, or give every client
              a preshared key with `wireguard-<host> rotate`.
            '';
          }
        ];

        environment.systemPackages = [ wgPeers ];

        my.postSwitch.checks.wireguard = "systemctl is-active --quiet wireguard-wg0.service";

        sops.secrets = {
          ${privateKey}.restartUnits = [ "wireguard-wg0.service" ];
        }
        // lib.mapAttrs' (
          name: _:
          lib.nameValuePair (psk name) {
            restartUnits = [ "wireguard-wg0-peer-${name}.service" ];
          }
        ) peers;

        networking = {
          wireguard.interfaces.wg0 = {
            ips = [ "${prefix}.1/24" ] ++ lib.optional hasIPv6 "${prefix6}1/64";
            listenPort = cfg.port;
            privateKeyFile = secretFile privateKey;
            peers = lib.mapAttrsToList (name: peer: {
              inherit name;
              inherit (peer) publicKey;
              allowedIPs = [ "${peer.address}/32" ] ++ lib.optional hasIPv6 "${address6 peer.address}/128";
              presharedKeyFile = secretFile (psk name);
            }) peers;
          };

          # filterForward takes nftables, and forwards only what comes from the VPN.
          nftables = {
            enable = true;
            # Ahead of the firewall's forward chain, which lets all from wg0 through.
            tables.wireguard-clients = {
              family = "inet";
              content = ''
                chain forward {
                  type filter hook forward priority filter - 10; policy accept;
                  iifname "wg0" oifname "wg0" drop comment "VPN clients do not reach one another"
                  iifname "wg0" ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 } jump local-network
                  iifname "wg0" ip6 daddr fc00::/7 jump local-network
                  ${jumpForOnLinkIPv6}
                }
                chain local-network {
                  ${acceptLocalClients}
                  drop
                }
              '';
            };
          };
          firewall = {
            allowedUDPPorts = [ cfg.port ];
            filterForward = true;
          };
          nat = {
            enable = true;
            enableIPv6 = hasIPv6;
            internalInterfaces = [ "wg0" ];
          };
        };
      })
    ]
  );
}
