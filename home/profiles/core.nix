# Core CLI & developer Home Manager profile for Thomas (safe on headless servers and GUI desktops alike).
{
  config,
  inputs,
  pkgs,
  inventory,
  ...
}:
let
  inherit (inventory) user;
in
{
  imports = [
    ../modules/ssh-config.nix
    ../modules/agent-shims.nix
    ../modules/opencode.nix
    ../modules/pi.nix
    ../modules/agent-identity.nix
    inputs.nix-index-database.homeModules.nix-index
  ];

  # `nix-locate <file>` and `, <command>` (run any nixpkgs program without installing it),
  # backed by the prebuilt database from `inputs.nix-index-database`.
  programs.nix-index.enable = true;
  programs.nix-index-database.comma.enable = true;

  # Syntax-highlighted, side-aware diffs for `git diff` / `git show` / `git log -p`.
  programs.delta = {
    enable = true;
    enableGitIntegration = true;
    options = {
      navigate = true;
      line-numbers = true;
    };
  };

  home.packages = [
    pkgs.nix-tree # interactive closure-size browser: `nix-tree /run/current-system`
    pkgs.nixd # Nix language server for editors
  ];

  programs.git = {
    enable = true;
    # Every commit and tag is signed with the SSH key; `git log --show-signature`
    # verifies locally against allowed_signers.
    signing = {
      format = "ssh";
      key = "${config.home.homeDirectory}/.ssh/thomas-signing.pub";
      signByDefault = true;
      # Agent commits (lib/agent-git.nix) are signed with the same key under the
      # agent address.
      allowedSigners = ''
        ${user.email} namespaces="git" ${user.sshKeys.gitSigning}
        ${user.agent.email} namespaces="git" ${user.sshKeys.gitSigning}
      '';
    };
    settings = {
      user = {
        name = user.fullName;
        inherit (user) email;
      };
      init.defaultBranch = "main";
      pull.rebase = false;
    };
  };

  programs.fastfetch.enable = true;

  # Fast, POSIX-compliant interactive Bash with prefix-filtered history search,
  # zero-fork git-aware prompt, fzf (Ctrl+R / Ctrl+T / Alt+C), and zoxide (`z`).
  programs.bash = {
    enable = true;
    enableCompletion = true;
    historySize = 50000;
    historyFileSize = 50000;
    historyControl = [
      "ignoreboth"
      "erasedups"
    ];
    historyIgnore = [
      "ls"
      "ll"
      "la"
      "cd"
      "pwd"
      "exit"
      "clear"
      "history"
    ];
    shellOptions = [
      "histappend"
      "checkwinsize"
      "globstar"
      "autocd"
      "cdspell"
      "dirspell"
      "cmdhist"
    ];
    shellAliases = {
      neofetch = "fastfetch";
      screenfetch = "fastfetch";
      ls = "ls --color=auto";
      ll = "ls -alh --color=auto";
      la = "ls -Ah --color=auto";
    };
    initExtra = ''
      # Zero-fork pure-Bash git branch reader (handles regular repos & worktrees).
      __prompt_git_branch() {
        local dir="$PWD" gitdir head
        while [ -n "$dir" ]; do
          if [ -d "$dir/.git" ]; then
            gitdir="$dir/.git"
            break
          elif [ -f "$dir/.git" ]; then
            IFS= read -r gitdir < "$dir/.git" || return
            gitdir="''${gitdir#gitdir: }"
            [[ "$gitdir" == /* ]] || gitdir="$dir/$gitdir"
            break
          fi
          dir="''${dir%/*}"
        done
        [ -n "$gitdir" ] && [ -r "$gitdir/HEAD" ] || return
        IFS= read -r head < "$gitdir/HEAD" || return
        case "$head" in
          "ref: refs/heads/"*) __git_branch=" (''${head#ref: refs/heads/})" ;;
          *) __git_branch=" (''${head:0:7})" ;;
        esac
      }

      __prompt_update() {
        local status=$?
        history -a
        __git_branch=""
        __prompt_git_branch
        local host_prefix="" status_badge=""
        if [ -n "''${SSH_CONNECTION:-}" ] || [ "$EUID" -eq 0 ]; then
          host_prefix='\[\e[33m\]\u@\h\[\e[0m\] '
        fi
        if [ "$status" -ne 0 ]; then
          status_badge=" \[\e[31m\][$status]\[\e[0m\]"
        fi
        PS1="''${host_prefix}\[\e[34m\]\w\[\e[0m\]\[\e[36m\]''${__git_branch}\[\e[0m\]''${status_badge} \[\e[1m\]\$\[\e[0m\] "
      }

      if [[ "''${PROMPT_COMMAND:-}" != *__prompt_update* ]]; then
        PROMPT_COMMAND="__prompt_update''${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
      fi
    '';
  };

  programs.readline = {
    enable = true;
    bindings = {
      # Up / Down arrows filter history by what is already typed on the line.
      "\\e[A" = "history-search-backward";
      "\\e[B" = "history-search-forward";
      # Application cursor key mode (tmux / alternate terminal modes).
      "\\eOA" = "history-search-backward";
      "\\eOB" = "history-search-forward";
      # Word navigation with Ctrl+Left/Right and Option+Left/Right.
      "\\e[1;5C" = "forward-word";
      "\\e[1;5D" = "backward-word";
      "\\e[1;3C" = "forward-word";
      "\\e[1;3D" = "backward-word";
    };
    variables = {
      completion-ignore-case = true;
      completion-map-case = true;
      show-all-if-ambiguous = true;
      show-all-if-unmodified = true;
      colored-stats = true;
      colored-completion-prefix = true;
      mark-symlinked-directories = true;
      skip-completed-text = true;
      page-completions = false;
      completion-query-items = 200;
      bell-style = "none";
    };
  };

  programs.fzf = {
    enable = true;
    enableBashIntegration = true;
    defaultCommand = "rg --files --hidden --glob '!.git'";
    fileWidget.command = "rg --files --hidden --glob '!.git'";
    defaultOptions = [
      "--height=40%"
      "--layout=reverse"
      "--border=none"
      "--info=inline"
    ];
  };

  programs.zoxide = {
    enable = true;
    enableBashIntegration = true;
  };

  # Automatically restart/start/stop Home Manager user services (e.g. folio-photosd)
  # whenever their unit definition or backing /nix/store package changes on rebuild.
  systemd.user.startServices = "sd-switch";

  # Keep ~/ minimal: only ~/Downloads and ~/Pictures are created; unused XDG
  # folders point at $HOME per the freedesktop spec so browsers/GTK apps do not
  # recreate ~/Music, ~/Videos, ~/Documents, ~/Desktop, ~/Templates, or ~/Public.
  xdg.userDirs = {
    enable = true;
    createDirectories = true;
    download = "${config.home.homeDirectory}/Downloads";
    pictures = "${config.home.homeDirectory}/Pictures";
    desktop = config.home.homeDirectory;
    documents = config.home.homeDirectory;
    music = config.home.homeDirectory;
    videos = config.home.homeDirectory;
    publicShare = config.home.homeDirectory;
    templates = config.home.homeDirectory;
    extraConfig.PROJECTS = "${config.home.homeDirectory}/work";
  };
}
