# Hunk: a terminal diff viewer that AI agents can drive and annotate.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.hunk;

  withoutUpdateNotice = pkgs.symlinkJoin {
    name = "hunk-${cfg.package.version}";
    paths = [ cfg.package ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/hunk --set-default HUNK_DISABLE_UPDATE_NOTICE 1
    '';
    inherit (cfg.package) meta;
  };

  agentNotice = "A Hunk review window is open beside you on this worktree's diff. Load the hunk-review skill and use `hunk session` commands for anything about the review or the user's notes.";

  promptContext = pkgs.writeShellApplication {
    name = "hunk-prompt-context";
    runtimeInputs = [
      withoutUpdateNotice
      pkgs.jq
    ];
    text = ''
      input=$(cat)
      cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0
      claude=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null) || exit 0
      [ -n "$cwd" ] && [ -n "$claude" ] || exit 0
      review=$(hunk session get --repo "$cwd" --json 2>/dev/null | jq -r '.session.sessionId // empty') || exit 0
      [ -n "$review" ] || exit 0
      seen="''${XDG_RUNTIME_DIR:-/tmp}/hunk-prompt-context/$claude-$review"
      [ -e "$seen" ] && exit 0
      mkdir -p "''${seen%/*}" && touch "$seen"
      jq -n --arg ctx ${lib.escapeShellArg agentNotice} \
        '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $ctx}}'
    '';
  };
in
{
  imports = [
    ./agent-deck.nix
    ./claude-code.nix
  ];

  options.my.hunk = {
    enable = lib.mkEnableOption ''
      Hunk, a terminal diff viewer that AI agents can drive and annotate. With
      `my.claudeCode`, Claude Code gets its hunk-review skill and is told when
      a Hunk window opens on its worktree. With `my.agentDeck`, agent-deck's
      Alt+H opens Hunk beside a session'';

    package = lib.mkPackageOption pkgs "hunk" {
      extraDescription = ''
        This flake's overlay makes that the llm-agents.nix build. The skill is
        read from its `share/hunk/skills/hunk-review`.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home.packages = [ withoutUpdateNotice ];

        # Only the file: hunk writes extensions/ and document-save-claims/ beside it.
        xdg.configFile."hunk/config.toml".source = (pkgs.formats.toml { }).generate "hunk-config.toml" {
          prompt_save_view_preferences = false;
          agent_notes = true;
        };

        programs.git.settings.alias = {
          hdiff = ''-c core.pager="hunk pager" diff'';
          hshow = ''-c core.pager="hunk pager" show'';
        };
      }

      (lib.mkIf config.my.claudeCode.enable {
        programs.claude-code = {
          skills.hunk-review = "${cfg.package}/share/hunk/skills/hunk-review";
          settings = {
            permissions.allow = [ "Bash(hunk session *)" ];
            hooks.UserPromptSubmit = [
              {
                hooks = [
                  {
                    type = "command";
                    command = lib.getExe promptContext;
                  }
                ];
              }
            ];
          };
        };
      })

      (lib.mkIf config.my.agentDeck.enable {
        my.agentDeck.settings.ui = {
          split_command = lib.mkDefault "${config.home.profileDirectory}/bin/hunk diff --watch";
          split_command_message = lib.mkDefault "${agentNotice} Reply in one line, then wait for me.";
        };
      })
    ]
  );
}
