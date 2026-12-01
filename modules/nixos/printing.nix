{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.printing;
  shared = cfg.shareWith != [ ];

  # cups-filters ships these outside the directory CUPS reads models from.
  genericPcl6 = pkgs.runCommand "generic-pcl6-ppds" { } ''
    install -Dm444 -t $out/share/cups/model ${pkgs.cups-filters}/share/ppd/cupsfilters/pxl{mono,color}.ppd
  '';
in
{
  options.my.printing = {
    enable = lib.mkEnableOption "CUPS, finding network printers over mDNS";

    printers = lib.mkOption {
      default = { };
      description = "Print queues to create, by name.";
      example = {
        office = {
          uri = "socket://192.0.2.10:9100";
          model = "pxlmono.ppd";
        };
      };
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            uri = lib.mkOption {
              type = lib.types.str;
              description = "Device URI, as `lpinfo -v` shows them.";
            };
            model = lib.mkOption {
              type = lib.types.str;
              default = "everywhere";
              description = ''
                Driver, as `lpinfo -m` shows them. `pxlmono.ppd` and
                `pxlcolor.ppd` are generic PCL 6. `everywhere` is driverless
                IPP, which needs the printer reachable when the queue is created.
              '';
            };
            description = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            location = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            options = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
              example = {
                PageSize = "A4";
              };
              description = "PPD options, as `lpoptions -l` shows them.";
            };
          };
        }
      );
    };

    default = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Name of the default queue.";
    };

    shareWith = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "@LOCAL"
        "192.0.2.0/24"
      ];
      description = ''
        Networks that may print to the queues, as the `Allow` of cupsd.conf
        takes them. `@LOCAL` is the networks this machine is on. With one or
        more, CUPS listens on port 631 and announces the queues over mDNS as
        AirPrint printers; a device on another network is refused. A network
        behind a router finds the queues only if the router relays mDNS.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services = {
      printing = {
        enable = true;
        drivers = [ genericPcl6 ];
      }
      // lib.optionalAttrs shared {
        # cupsd's own sockets: on systemd's, an IPv4 client comes as ::ffff:a.b.c.d,
        # which an IPv4 network in allowFrom does not match.
        startWhenNeeded = false;
        listenAddresses = [ "*:631" ];
        allowFrom = cfg.shareWith;
        browsing = true;
        openFirewall = true;
      };
      avahi = {
        enable = true;
        nssmdns4 = true;
        openFirewall = true;
        settings.publish = lib.mkIf shared {
          disable-publishing = false;
          disable-user-service-publishing = false;
          publish-addresses = true;
        };
      };
    };

    hardware.printers = {
      ensureDefaultPrinter = cfg.default;
      ensurePrinters = lib.mapAttrsToList (name: p: {
        inherit name;
        inherit (p) model description location;
        deviceUri = p.uri;
        ppdOptions = p.options // lib.optionalAttrs shared { printer-is-shared = "true"; };
      }) cfg.printers;
    };
  };
}
