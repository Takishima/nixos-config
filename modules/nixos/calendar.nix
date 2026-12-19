# The secret address of an ICS calendar feed, for my.calendar in home-manager.
{ config, lib, ... }:
let
  cfg = config.my.calendar;
  secret = "calendar/ics_url";
in
{
  imports = [ ./secrets.nix ];

  options.my.calendar = {
    enable = lib.mkEnableOption ''
      a calendar subscription. The sops file holds the feed's address as
      `calendar/ics_url`. Only `user` can read it, and that user's
      home-manager syncs the feed for khal and Noctalia'';

    user = lib.mkOption {
      type = lib.types.str;
      example = "alice";
      description = "The user who reads the feed.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      (lib.mkIf (config.my.secrets.has secret) { sops.secrets.${secret}.owner = cfg.user; })
      (lib.mkIf (!config.my.secrets.has secret) {
        warnings = [ "my.calendar: the sops file lacks ${secret}, so no calendar is synced." ];
      })
    ]
  );
}
