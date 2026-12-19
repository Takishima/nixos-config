# agent-deck: a tmux session manager for parallel AI coding agents.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.agentDeck;
  ad = lib.getExe cfg.package;
  jq = lib.getExe pkgs.jq;
  # agent-deck rewrites config.toml from its settings UI, so a store symlink would break it.
  configPath = "${config.xdg.configHome}/agent-deck/config.toml";

  ancestorGroups = lib.unique (
    lib.sort lib.lessThan (
      lib.concatMap (
        name:
        let
          parts = lib.splitString "/" name;
        in
        lib.genList (i: lib.concatStringsSep "/" (lib.take (i + 1) parts)) (lib.length parts - 1)
      ) (lib.attrNames cfg.groups)
    )
  );
  nestedByParent = lib.groupBy dirOf (
    lib.filter (lib.hasInfix "/") (ancestorGroups ++ lib.attrNames cfg.groups)
  );
  expandHome =
    path:
    if lib.hasPrefix "~/" path then config.home.homeDirectory + lib.removePrefix "~" path else path;

  agentDeckHook =
    {
      matcher ? null,
      async ? false,
      env ? "",
    }:
    [
      (
        lib.optionalAttrs (matcher != null) { inherit matcher; }
        // {
          hooks = [
            (
              {
                type = "command";
                command = "${env}${config.home.profileDirectory}/bin/agent-deck hook-handler";
              }
              // lib.optionalAttrs async { async = true; }
            )
          ];
        }
      )
    ];
in
{
  imports = [ ./claude-code.nix ];

  options.my.agentDeck = {
    enable = lib.mkEnableOption "agent-deck, a tmux session manager for parallel AI coding agents";

    package = lib.mkPackageOption pkgs "agent-deck" {
      extraDescription = "This flake's overlay makes that the llm-agents.nix build.";
    };

    settings = lib.mkOption {
      inherit (pkgs.formats.toml { }) type;
      default = { };
      example = {
        claude.auto_mode = true;
        ui.sidebar_density = "compact";
      };
      description = ''
        Deep-merged into `~/.config/agent-deck/config.toml` on every switch.
        These keys override edits made from agent-deck's settings UI; other
        keys are left alone.
      '';
    };

    groups = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        nix = "~/code/nix";
        "nix/nixos-config" = "~/code/nix/nixos-config";
      };
      description = ''
        Session groups, mapped to the directory new sessions in the group start
        in. `nix/nixos-config` nests the group under `nix`, which is created
        with no default path; an existing top-level `nixos-config` moves there
        with its sessions. A switch creates missing groups and resets their
        default path, but never deletes a group dropped from this set. It also
        sorts the top-level groups, and the groups declared here within their
        parent, by name.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    home = {
      packages = [ cfg.package ];

      activation.mergeAgentDeckConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run mkdir -p ${lib.escapeShellArg (dirOf configPath)}
        [ -f ${lib.escapeShellArg configPath} ] || run touch ${lib.escapeShellArg configPath}
        AD_SETTINGS=${lib.escapeShellArg (builtins.toJSON cfg.settings)} \
          run ${lib.getExe pkgs.yq-go} -i -p toml -o toml '. *= (strenv(AD_SETTINGS) | from_json)' \
          ${lib.escapeShellArg configPath}
      '';

      activation.agentDeckGroups = lib.hm.dag.entryAfter [ "mergeAgentDeckConfig" ] ''
        adGroup() {
          local path=$1 leaf=''${1##*/} parent=
          shift
          [[ $path == */* ]] && parent=''${path%/*}
          ${ad} group show "$path" >/dev/null 2>&1 && return
          if [ -n "$parent" ] && ${ad} group show "$leaf" >/dev/null 2>&1; then
            run ${ad} group change "$leaf" "$parent"
          else
            run ${ad} group create "$leaf" ''${parent:+--parent "$parent"} --max-concurrent 0 -q "$@"
          fi
        }
        ${lib.concatMapStrings (parent: ''
          adGroup ${lib.escapeShellArg parent} || warnEcho "agent-deck: could not set up group ${parent}"
        '') ancestorGroups}
        ${lib.concatStrings (
          lib.mapAttrsToList (
            name: path:
            let
              n = lib.escapeShellArg name;
              p = lib.escapeShellArg (expandHome path);
            in
            ''
              { adGroup ${n} --default-path ${p} \
                && run ${ad} group update ${n} --default-path ${p} -q; } \
                || warnEcho "agent-deck: could not set up group ${name}"
            ''
          ) cfg.groups
        )}
        i=0
        for g in $(${ad} group list --json \
            | ${jq} -r '[.groups[].path | select(contains("/") | not)] | sort[]'); do
          run ${ad} group reorder "$g" --position "$i" -q || warnEcho "agent-deck: could not reorder group $g"
          i=$((i + 1))
        done
        ${lib.concatStrings (
          lib.mapAttrsToList (
            _: children:
            lib.concatStrings (
              lib.imap0 (i: g: ''
                run ${ad} group reorder ${lib.escapeShellArg g} --position ${toString i} -q \
                  || warnEcho "agent-deck: could not reorder group ${g}"
              '') children
            )
          ) nestedByParent
        )}
      '';
    };

    programs.claude-code.settings = lib.mkIf config.my.claudeCode.enable {
      # agent-deck counts the usage feed as wired only when `-p` names the slot.
      statusLine = lib.mkDefault {
        type = "command";
        command = "${config.home.profileDirectory}/bin/agent-deck -p default usage statusline-wrap";
      };

      # Mirrors hookEventConfigs in agent-deck's internal/session/claude_hooks.go.
      hooks = {
        SessionStart = agentDeckHook { async = true; };
        UserPromptSubmit = agentDeckHook { };
        PreToolUse = agentDeckHook { env = "AGENTDECK_PRETOOL_SYNC=1 "; };
        Stop = agentDeckHook { env = "AGENTDECK_STOP_SYNC=1 "; };
        PermissionRequest = agentDeckHook { };
        Notification = agentDeckHook {
          matcher = "permission_prompt|elicitation_dialog";
          async = true;
        };
        SessionEnd = agentDeckHook { async = true; };
        PreCompact = agentDeckHook { };
      };
    };
  };
}
