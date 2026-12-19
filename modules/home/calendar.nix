# A read-only calendar from an ICS feed: vdirsyncer syncs it, khal and Noctalia show it.
{
  config,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  cfg = config.my.calendar;
  feed = osConfig.sops.secrets."calendar/ics_url" or null;

  nextMeeting = pkgs.writeShellApplication {
    name = "next-meeting";
    runtimeInputs = [
      config.programs.khal.package
      pkgs.gawk
      pkgs.gnused
      pkgs.libnotify
    ];
    text = ''
      fmt="{start-time}{tab}{start-date}{tab}{title}{tab}{location}"
      timed() { awk -F '\t' '$1 != ""'; }

      body=""
      while IFS=$'\t' read -r time _ title location; do
        body+="Now $time · $title"$'\n'"''${location:-No location}"$'\n\n'
      done < <(khal at --day-format "" --format "$fmt" now | timed)

      next=$(khal list --once --day-format "" --notstarted --format "$fmt" now 7d | timed | sed -n 1p)
      if [[ -n $next ]]; then
        IFS=$'\t' read -r time date title location <<<"$next"
        body+="Next $time $date · $title"$'\n'"''${location:-No location}"
      else
        body+="No meeting in the next 7 days"
      fi
      notify-send -a Calendar "Meetings" "$body"
    '';
  };
in
{
  imports = [ ./noctalia.nix ];

  options.my.calendar.enable =
    lib.mkEnableOption "the calendar of the NixOS option `my.calendar`"
    // {
      default = feed != null && feed.owner == config.home.username;
      defaultText = lib.literalMD "whether this user owns the NixOS secret `calendar/ics_url`";
    };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = feed != null;
        message = "my.calendar needs the NixOS option my.calendar, with `calendar/ics_url` in the sops file.";
      }
    ];

    accounts.calendar = {
      basePath = ".local/share/calendars";
      accounts.feed = {
        remote.type = "http";
        local = {
          type = "filesystem";
          fileExt = ".ics";
        };
        vdirsyncer = {
          enable = true;
          urlCommand = [
            "cat"
            feed.path
          ];
        };
        khal = {
          enable = true;
          readOnly = true;
        };
        noctalia.enable = config.my.desktop.noctalia.enable;
      };
    };

    home.packages = [ nextMeeting ];

    xdg.desktopEntries.next-meeting = {
      name = "Next meeting";
      comment = "Show the current and next meetings";
      exec = "next-meeting";
      icon = "x-office-calendar";
      categories = [ "Office" ];
    };

    services.vdirsyncer.enable = true;

    programs = {
      vdirsyncer.enable = true;
      khal = {
        enable = true;
        locale.timeformat = "%H:%M";
      };
    };

    my.desktop.niri.extraBinds = lib.mkIf config.my.desktop.niri.enable {
      "Mod+M" = config.my.desktop.niri.lib.spawn "Current and next meeting" [ "next-meeting" ];
    };
  };
}
