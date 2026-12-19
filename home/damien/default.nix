# Machines Damien works on. Each host adds its own file on top.
{
  imports = [ ./base.nix ];

  my = {
    emacs.enable = true;

    claudeCode.enable = true;
    agentDeck = {
      enable = true;
      settings = {
        theme = "system";
        sync_title = true;
        claude = {
          dangerous_mode = false;
          auto_mode = true;
        };
        global_search = {
          enabled = true;
          tier = "auto";
        };
        logs = {
          max_size_mb = 40;
          max_lines = 25000;
          remove_orphans = true;
        };
        updates = {
          auto_install = true;
          auto_restart = true;
          check_enabled = true;
        };
        preview = {
          show_output = true;
          show_analytics = true;
          show_notes = false;
          notes_output_split = 0.33;
        };
        maintenance.enabled = true;
        system_stats = {
          enabled = true;
          refresh_seconds = 5;
          format = "compact";
          show = [
            "cpu"
            "ram"
            "disk"
            "network"
          ];
        };
        feedback.disabled = true;
        security.auto_trust_folders = true;
        ui = {
          embedded_terminal = false;
          sidebar_density = "compact";
          preview_pct = 83;
        };
        worktree.default_location = "~/code/ai_work_trees";
      };
      groups = {
        "nix/nixos-config" = "~/code/nix/nixos-config";
        "emacs/emacs-config" = "~/code/emacs/emacs-config";
      };
    };
    aiSkills = {
      enable = true;
      roots = [ ../../skills ];
    };
  };

  # Work checkouts keep their own identity.
  programs.git.includes = [
    {
      condition = "gitdir:~/code/hexagon/";
      path = "~/code/hexagon/.gitconfig";
    }
  ];
}
