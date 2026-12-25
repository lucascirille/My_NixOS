{
  config,
  pkgs,
  username,
  inputs,
  osConfig,
  ...
}:

let
  # Define the absolute path to your dotfiles directory
  dotfiles = "${config.home.homeDirectory}/.dotfiles";
  thunarPasteImage = pkgs.writeShellScriptBin "thunar-paste-image" ''
    TARGET="$1"
    
    if [ -d "$TARGET" ]; then
      DIR="$TARGET"
    else
      DIR=$(${pkgs.coreutils}/bin/dirname "$TARGET")
    fi

    cd "$DIR" || exit 1

    export DISPLAY="''${DISPLAY:-:0}"
    export XAUTHORITY="''${XAUTHORITY:-$HOME/.Xauthority}"

    FILENAME="imagen_$(date +%Y%m%d_%H%M%S).png"

    # Intenta pegar desde el 'clipboard' normal. Si falla, intenta desde el 'primary'.
    if ${pkgs.xclip}/bin/xclip -selection clipboard -t image/png -o > "$FILENAME" 2>/dev/null; then
      ${pkgs.libnotify}/bin/notify-send "Thunar" "Imagen pegada con éxito."
    elif ${pkgs.xclip}/bin/xclip -selection primary -t image/png -o > "$FILENAME" 2>/dev/null; then
      ${pkgs.libnotify}/bin/notify-send "Thunar" "Imagen pegada (desde portapapeles primario)."
    else
      rm -f "$FILENAME"
      ${pkgs.libnotify}/bin/notify-send "Thunar Error" "El portapapeles está vacío o no es una imagen." -u critical
    fi
  '';
# wrapFirejail: A Nix function that wraps an application's binaries in Firejail.
# It intercepts the binaries and .desktop files to ensure they run sandboxed.
# `lib.hiPrio` ensures these wrapped versions take priority in your $PATH.
wrapFirejail = pkg: pkgs.lib.hiPrio (pkgs.symlinkJoin {
  name = "${pkg.name}-firejailed";
  
  # Link all files from the original package into this new derivation
  paths = [ pkg ];
  
  # The bash script that executes after the symlinks are created
  postBuild = ''
    # Prevent bash loops from failing if a directory is empty or doesn't exist
    shopt -s nullglob

    # ==========================================
    # 1. AUTO-PATCH CLI BINARIES (The Smart Bridge)
    # ==========================================
    # Replace symlinked binaries with custom shell scripts.
    if [ -d "$out/bin" ]; then
      for f in "$out/bin/"*; do
        # Ensure it's a file, skip if it isn't
        [ -f "$f" ] || continue
        
        # Extract just the binary name (e.g., "brave" from "/nix/store/.../bin/brave")
        binName=$(basename "$f")
        
        # Remove the original Nix store symlink to make room for our script
        rm -f "$f"
        
        # Create a new executable script in its place using a heredoc block.
        # Note: Execution paths are wrapped in double-quotes ("...") to 
        # safely handle any spaces in the filenames, preventing shell expansion errors.
        cat <<EOF > "$f"
#!/bin/sh
# If NixOS has already created a system-level wrapper for this app, route through it
if [ -x "/run/current-system/sw/bin/$binName" ]; then
  exec "/run/current-system/sw/bin/$binName" "\$@"
# Otherwise, sandbox the raw binary from the Nix store using firejail
else
  exec firejail "${pkg}/bin/$binName" "\$@"
fi
EOF
        # Make the newly created wrapper script executable
        chmod +x "$f"
      done
    fi

    # ==========================================
    # 2. AUTO-PATCH GUI .DESKTOP FILES
    # ==========================================
    # Ensure application launchers (like Rofi) use the newly wrapped binaries
    if [ -d "$out/share/applications" ]; then
      for desktop in "$out/share/applications/"*.desktop; do
        # Ensure it's a file, skip if it isn't
        [ -f "$desktop" ] || continue
        
        # OPTIMIZATION: Only rewrite the file if it actually contains an absolute Nix path.
        # This saves disk I/O and speeds up the build by skipping files that don't need patching.
        if grep -qE '^(Exec|TryExec)=/nix/store' "$desktop"; then
          # Strip the absolute path. 
          # Example: 'Exec=/nix/store/123-app/bin/app %u' -> 'Exec=app %u'
          # We use '@' as the sed delimiter to avoid conflicts with regex '|' and path '/'.
          sed -E 's@^(Exec|TryExec)=/[^ ]+/bin/([^ ]+)@\1=\2@g' "$desktop" > "$desktop.tmp"
          
          # Delete the read-only symlink and replace it with our modified, writable file
          rm -f "$desktop"
          mv "$desktop.tmp" "$desktop"
        fi
      done
    fi
  '';
});

  # Askpass
  nixos-askpass = pkgs.writeShellScriptBin "nixos-askpass" ''
    ${pkgs.libnotify}/bin/notify-send "NixOS Build" "🔐 Password required to start NixOS Build." -u normal -t 5000
    ${pkgs.rofi}/bin/rofi -dmenu -password -p "🔐 Sudo Password" -theme-str ' mainbox {children: [inputbar];}'
  '';

# Build & Commit (nos) — local o remoto vía --remote
  nos-script = pkgs.writeShellScriptBin "nos" ''

    # --- HELPER FUNCTIONS ---

    notify() {
      local message="$1"
      local urgency="$2"
      local timeout="$3"
      ${pkgs.libnotify}/bin/notify-send "$NOTIFY_TITLE" "$message" -u "$urgency" -t "$timeout"
    }

    retry_command() {
      local max_attempts=5
      local delay=5
      local attempt=1
      local command_desc="$1"
      shift

      while [ $attempt -le $max_attempts ]; do
        if "$@"; then
          return 0
        fi
        if [ $attempt -lt $max_attempts ]; then
          echo "⚠️ $command_desc failed. Retrying in $delay seconds... ($attempt/$max_attempts)"
          sleep $delay
        fi
        attempt=$((attempt+1))
      done
      return 1
    }

# --- ARGUMENT PARSING ---

    REMOTE_HOST=""
    if [ "$1" = "--remote" ]; then
      if [ -z "$2" ]; then
        echo "❌ Missing remote host (usage: nos --remote user@host [config])"
        exit 1
      fi
      REMOTE_HOST="$2"
      shift 2
    fi

    TARGET_CONFIG="$1"
    if [ -z "$TARGET_CONFIG" ]; then
      TARGET_CONFIG=$(hostname)
    fi

    if [ -n "$REMOTE_HOST" ]; then
      FLAKE_DIR="$PWD"
      NOTIFY_TITLE="NixOS VPS Build ($TARGET_CONFIG)"
    else
      FLAKE_DIR="$HOME/.dotfiles"
      NOTIFY_TITLE="NixOS Build"
    fi

    # --- MAIN SCRIPT ---

    cd "$FLAKE_DIR" || exit 1

    if [ ! -f "flake.nix" ]; then
      echo "❌ No flake.nix found in $FLAKE_DIR. Aborting."
      notify "❌ No flake.nix in $FLAKE_DIR" "critical" "10000"
      exit 1
    fi

    echo "📂 Using flake directory: $FLAKE_DIR"
    echo "📥 Fetching and integrating remote changes..."
    if ! retry_command "Pull" git pull --rebase --autostash; then
      echo "❌ Git pull failed after 5 attempts! Please check your connection or resolve merge conflicts."
      notify "❌ Git pull failed!" "critical" "10000"
      exit 1
    fi

    git add .

    build_success=false

    if [ -n "$REMOTE_HOST" ]; then
      echo "🔨 Building & deploying '$TARGET_CONFIG' on $REMOTE_HOST..."
      if nixos-rebuild switch \
        --flake .#"$TARGET_CONFIG" \
        --target-host "$REMOTE_HOST" \
        --build-host "$REMOTE_HOST" \
        --sudo \
        --use-substitutes; then
        build_success=true
      fi
    else
      echo "🔐 Authenticating..."
      if ! sudo -A -v 2>/dev/null; then
        echo "❌ Authentication failed!"
        notify "❌ Authentication failed!" "critical" "10000"
        exit 1
      fi

      if [ -z "$NIXOS_SPECIALISATION" ]; then
        echo "🔨 Building NixOS configuration: $TARGET_CONFIG..."
        if nh os switch ~/.dotfiles#"$TARGET_CONFIG" -- --refresh; then
          build_success=true
        fi
      else
        echo "🔨 Building NixOS Specialisation: $NIXOS_SPECIALISATION for $TARGET_CONFIG..."
        if nh os switch ~/.dotfiles#"$TARGET_CONFIG" -s "$NIXOS_SPECIALISATION" -- --refresh; then
          build_success=true
        fi
      fi
    fi

    if [ "$build_success" = true ]; then
      echo "✅ Build successful!"
      notify "✅ Build successful! System updated." "normal" "10000"

      if ! git diff-index --quiet HEAD --; then
        echo "🤖 Generating AI commit message..."
        COMMIT_MSG=""

        if [ -r /run/secrets/ai_models ]; then
          GEMINI_KEY=$(grep '^GEMINI_API_KEY=' /run/secrets/ai_models | cut -d= -f2- | tr -d '[:space:]' || true)

          if [ -n "$GEMINI_KEY" ]; then
            DIFF=$(git diff --cached | head -c 50000)

            PAYLOAD=$(${pkgs.jq}/bin/jq -n --arg diff "$DIFF" '{
              contents: [{
                parts: [{
                  text: ("You are a Git commit message generator for a NixOS dotfiles repository. Follow the Conventional Commits specification (feat, fix, chore, docs, refactor, style, etc.).\n\nFormat:\n<type>(<scope>): <imperative summary under 72 chars>\n\n- <bullet point details>\n\nStrict rules: Output ONLY the raw commit message. No markdown codeblocks, no conversational explanations.\n\nDiff:\n" + $diff)
                }]
              }],
              generationConfig: {
                temperature: 0.2,
                maxOutputTokens: 1024,
                thinkingConfig: { thinkingBudget: 0 }
              }
            }')

            RESPONSE=$(${pkgs.curl}/bin/curl -s --max-time 6 -X POST \
              "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent" \
              -H "x-goog-api-key: $GEMINI_KEY" \
              -H "Content-Type: application/json" \
              -d "$PAYLOAD" || true)

            RAW_MSG=$(echo "$RESPONSE" | ${pkgs.jq}/bin/jq -r '.candidates[0].content.parts[0].text // empty' 2>/dev/null || true)
            if [ -n "$RAW_MSG" ]; then
              COMMIT_MSG=$(echo "$RAW_MSG" | sed -e 's/^\x60\x60\x60[a-zA-Z]*//g' -e 's/\x60\x60\x60$//g' | sed -e '/./,$!d')
            fi
          fi
        fi

        if [ -z "$(echo "$COMMIT_MSG" | tr -d '[:space:]')" ]; then
          COMMIT_MSG="Auto-commit ($TARGET_CONFIG): $(date '+%Y-%m-%d %H:%M:%S')"
        fi

        echo "📦 Committing configuration to Git:"
        echo "----------------------------------------"
        echo "$COMMIT_MSG"
        echo "----------------------------------------"
        git commit -m "$COMMIT_MSG"

        echo "🚀 Pushing to remote..."
        if ! retry_command "Push" git push; then
          echo "⚠️ Git push failed after 5 attempts, but your system is successfully built and committed locally."
          notify "⚠️ Build successful, but git push failed!" "normal" "15000"
        fi
      else
        echo "🧹 Working tree clean. Nothing to commit."
      fi
    else
      echo "❌ Rebuild failed! Aborting Git commit and push."
      notify "❌ Build failed! Check terminal for errors." "critical" "15000"
      exit 1
    fi
  '';

  # Test Configuration (not) — local o remoto vía --remote
  not-script = pkgs.writeShellScriptBin "not" ''
    REMOTE_HOST=""
    if [ "$1" = "--remote" ]; then
      if [ -z "$2" ]; then
        echo "❌ Missing remote host (usage: not --remote user@host [config])"
        exit 1
      fi
      REMOTE_HOST="$2"
      shift 2
    fi

    TARGET_CONFIG="$1"
    if [ -z "$TARGET_CONFIG" ]; then
      TARGET_CONFIG=$(hostname)
    fi

    if [ -n "$REMOTE_HOST" ]; then
      if [ ! -f "./flake.nix" ]; then
        echo "❌ No flake.nix found in $PWD. Aborting."
        exit 1
      fi
      echo "🧪 Testing NixOS configuration '$TARGET_CONFIG' from $PWD on $REMOTE_HOST..."
      nixos-rebuild test \
        --flake .#"$TARGET_CONFIG" \
        --target-host "$REMOTE_HOST" \
        --build-host "$REMOTE_HOST" \
        --sudo \
        --use-substitutes
    elif [ -z "$NIXOS_SPECIALISATION" ]; then
      echo "🧪 Testing NixOS configuration: $TARGET_CONFIG..."
      nh os test ~/.dotfiles#"$TARGET_CONFIG" -- --refresh
    else
      echo "🧪 Testing NixOS Specialisation: $NIXOS_SPECIALISATION for $TARGET_CONFIG..."
      nh os test ~/.dotfiles#"$TARGET_CONFIG" -s "$NIXOS_SPECIALISATION" -- --refresh
    fi
  '';

  # Wrappers de 1 línea para el VPS
  nos-vps-script = pkgs.writeShellScriptBin "nos-vps" ''
    exec ${nos-script}/bin/nos --remote "''${2:-neit@144.22.246.27}" "''${1:-neit-fabric}"
  '';

  not-vps-script = pkgs.writeShellScriptBin "not-vps" ''
    exec ${not-script}/bin/not --remote "''${2:-neit@144.22.246.27}" "''${1:-neit-fabric}"
  '';


changeThemeScript = pkgs.writeShellScriptBin "change-theme" ''
    # Prevent globbing errors if no files match our search patterns
    shopt -s nullglob

    # Helper function to send progress notifications to your desktop
    send_notification() {
        ${pkgs.libnotify}/bin/notify-send -a "Theme Switcher" -h string:x-canonical-private-synchronous:theme-progress "$@"
    }
    
    WORKSHOP_DIR="$HOME/.local/share/Steam/steamapps/workshop/content/431960"

    # ---------------------------------------------------------
    # STEP 1: Wallpaper Selection (GUI)
    # Opens nsxiv in grid mode to display all Workshop thumbnails.
    # User navigates with arrows, marks with 'm', and quits with 'q'.
    # ---------------------------------------------------------
    PREVIEWS=$(${pkgs.nsxiv}/bin/nsxiv -t -o "$WORKSHOP_DIR"/*/*.{jpg,png,gif})

    # Exit silently if the user closed the window without marking anything
    if [ -z "$PREVIEWS" ]; then
        exit 0
    fi

    # ---------------------------------------------------------
    # STEP 2: Path Extraction
    # Isolates the first marked image, finds its parent folder, 
    # and extracts the 10-digit Steam Workshop ID.
    # ---------------------------------------------------------
    PREVIEW_SELECTED=$(echo "$PREVIEWS" | head -n 1)
    WALLPAPER_DIR=$(dirname "$PREVIEW_SELECTED")
    WALLPAPER_ID=$(basename "$WALLPAPER_DIR")

    IMAGE_PATH="$HOME/.dotfiles/home/assets/wallpapers/current.jpg"
    TEXT_PATH="$HOME/.dotfiles/home/assets/wallpaper-id.txt"

    echo "Generating new color palette for Stylix..."
    send_notification -i "$PREVIEW_SELECTED" "Theme Update" "Processing image..." -h int:value:20

# ---------------------------------------------------------
    # STEP 3: Image Processing (Video Fallback Logic)
    # Extracts a pure frame from the raw video file to generate colors.
    # If it's a 2D/3D Scene (no video), it falls back to the thumbnail.
    # ---------------------------------------------------------
    VIDEOS=("$WALLPAPER_DIR"/*.{mp4,webm,avi,mkv})
    
    if [ ''${#VIDEOS[@]} -gt 0 ]; then
        VIDEO_FILE="''${VIDEOS[0]}"
        echo "Video found! Extracting pure frame at 00:00:01..."
        
        # Extracts 1 frame at the 1-second mark to bypass black intro screens
        if ! ${pkgs.ffmpeg}/bin/ffmpeg -y -ss 00:00:01 -i "$VIDEO_FILE" -frames:v 1 "$IMAGE_PATH" -hide_banner -loglevel error; then
            send_notification -u critical -i "$PREVIEW_SELECTED" "Theme Error" "Failed to process video file!"
            exit 1
        fi
    else
        echo "No video found. Falling back to original thumbnail..."
        
        # Uses the static Workshop preview image
        if ! ${pkgs.ffmpeg}/bin/ffmpeg -y -i "$PREVIEW_SELECTED" -frames:v 1 "$IMAGE_PATH" -hide_banner -loglevel error; then
            send_notification -u critical -i "$PREVIEW_SELECTED" "Theme Error" "Failed to process thumbnail image!"
            exit 1
        fi
    fi
    
    # Save the Workshop ID so the Nix module knows which wallpaper to load
    echo -n "$WALLPAPER_ID" > "$TEXT_PATH"

    # ---------------------------------------------------------
    # STEP 4: System Rebuild
    # Triggers your 'nos' alias to recompile the NixOS configuration
    # and apply the new Stylix colors across the system.
    # ---------------------------------------------------------
    echo "Running system rebuild (nos)..."
    send_notification -i "$IMAGE_PATH" "Theme Update" "Running system rebuild..." -h int:value:50
    
    if ! ${nos-script}/bin/nos; then
        echo "Rebuild failed, aborting theme application."
        send_notification -u critical -i "$IMAGE_PATH" "Theme Error" "Rebuild failed. Aborting."
        exit 1
    fi

    # ---------------------------------------------------------
    # STEP 5: Service Restart & Cleanup
    # Restarts the wallpaper engine to apply the new background,
    # aggressively killing ghost processes to prevent audio bugs.
    # ---------------------------------------------------------
    echo "Applying background update..."
    send_notification -i "$IMAGE_PATH" "Theme Update" "Restarting wallpaper engine..." -h int:value:80
    
    systemctl --user stop linux-wallpaperengine.service
    pkill -9 linux-wallpaperengine 2>/dev/null || true
    pkill -9 mpv 2>/dev/null || true
    
    systemctl --user reset-failed linux-wallpaperengine.service
    systemctl --user start linux-wallpaperengine.service

    echo "Theme applied successfully!"
    send_notification -i "$IMAGE_PATH" "Theme Update" "Theme fully applied!" -h int:value:100
  '';

  # Provide a wine64 symlink to satisfy winetricks WoW64 checks
  wineRunner = pkgs.symlinkJoin {
    name = pkgs.wineWow64Packages.stagingFull.name;
    paths = [ pkgs.wineWow64Packages.stagingFull ];
    postBuild = ''
      ln -sf wine $out/bin/wine64
    '';
  };
in
{
  imports = [
    inputs.hermes-agent.homeManagerModules.default
  ];
  home.username = username;
  home.homeDirectory = "/home/${username}";

  home.sessionVariables = {
    SUDO_EDITOR = "${pkgs.neovim}/bin/nvim";
    EDITOR = "${pkgs.neovim}/bin/nvim";
    # Tells 'nh' where your flake lives so you don't need to pass paths manually
    NH_FLAKE = "${config.home.homeDirectory}/.dotfiles";
    SUDO_ASKPASS = "${nixos-askpass}/bin/nixos-askpass";
  };




home.packages = with pkgs;
    # ==========================================
    # 🛡️ Firejailed Apps (No HM modules)
    # ==========================================
    (map wrapFirejail [
      config.programs.chromium.finalPackage
      config.programs.feh.package
      config.programs.mpv.package
      config.programs.obsidian.package
      config.programs.vesktop.package
      config.programs.zathura.package
      foliate       # Ebook reader
      libreoffice
      nsxiv         # Fast, lightweight image viewer
      spotify
    ]) 
    ++ 
    # ==========================================
    # 📦 System & User Packages
    # ==========================================
    [
      # --- 📜 Custom Scripts ---
      changeThemeScript
      nixos-askpass
      nos-script
      not-script
      nos-vps-script
      not-vps-script
      thunarPasteImage

      # --- 💻 Development & Programming ---
      fd
      fzf
      gcc
      gnumake
      inputs.workmux.packages.${pkgs.stdenv.hostPlatform.system}.default
      jq
      lua-language-server
      neovim
      nil
      nodejs_22
      ripgrep
      sesh
      silicon
      sqlite
      tree-sitter
      (texlive.withPackages (ps: with ps; [
        scheme-medium
        enumitem
        fontspec
        tcolorbox
        titlesec
        qrcode
        textpos
      ])) # LaTeX

      # --- 🦀 Rust Toolchain & Utilities ---
      rustc
      cargo
      rustfmt
      clippy
      rust-analyzer
      cargo-watch
      cargo-edit
      cargo-audit
      cargo-expand
      bacon
      pkg-config
      openssl

      # --- ☁️ Infrastructure as Code (OpenTofu & OCI) ---
      opentofu              # OpenTofu CLI (tofu) - IaC declarativo open-source
      tofu-ls               # OpenTofu Language Server para Neovim (hover, schemas OCI, fmt)
      tflint                # Linter estático para detectar errores y malas prácticas HCL
      trivy                 # Auditor de seguridad IaC (trivy config .)
      oci-cli               # Oracle Cloud CLI para inspeccionar límites y recursos Always Free

      # --- 🛠️ CLI Tools & System Utilities ---
      bat
      bubblewrap
      cabextract
      fio
      libnotify
      mat2                  # Metadata stripper
      nh                    # Nix helper
      nix-output-monitor
      qdiskinfo
      wget
      xclip
      xdotool
      zoxide
      cdrtools
      lame

      # --- 🗜️ Archives & Compression ---
      gnutar
      ouch                  # Unified compression tool
      p7zip
      unzip
      zip
      unrar

      # --- 🔐 Security & Pentesting ---
      bloodhound-ce         # AD Graph analyzer
      burpsuite             # Web proxy
      hashcat               # GPU hash cracker

      # --- 🖥️ Virtualization & Containers ---
      docker-compose
      spice
      spice-gtk
      spice-protocol
      virt-manager
      virt-viewer
      virtio-win
      win-spice

      # --- 🌐 Networking Lab ---
      gns3-gui
      gns3-server

      # --- 🎨 Desktop, GUI & Media ---
      ddnet                 # Game
      ffmpegthumbnailer
      gcalcli
      inputs.shulkersync.packages.${pkgs.stdenv.hostPlatform.system}.default
      linux-wallpaperengine
      love
      maim                  # Screenshot tool
      mangojuice
      networkmanagerapplet
      pamixer
      pavucontrol
      poppler
      qalculate-gtk
      rofi
      rofimoji

      # --- 🖌️ Graphics & Design ---
      inkscape
      gimp
      kdePackages.kdenlive
      blender
    ];

  
  programs.ttyper.enable = true;

programs.opencode = {
    enable = true;

    settings = {
      # 1. Establecemos el más rápido como predeterminado al abrir
      model = "ollama/qwen3.5:4b"; 
      
      provider = {
        ollama = {
          npm = "@ai-sdk/openai-compatible";
          name = "Ollama";
          options = {
            baseURL = "http://127.0.0.1:11434/v1";
          };
          # 2. Declaramos ambos modelos en la lista
          models = {
            "qwen3.5:4b" = {
              name = "qwen3.5:4b";
            };
            "qwen2.5-coder:7b" = {
              name = "qwen2.5-coder:7b";
            };
          };
        };
      };
    };

    enableMcpIntegration = true;

    extraPackages = with pkgs; [
      ripgrep
      git
    ];
  };

  programs.antigravity-cli = {
    enable = true;
    # Tell the module to use the flake's package instead of looking in standard nixpkgs
    package = inputs.antigravity-nix.packages.${pkgs.stdenv.hostPlatform.system}.google-antigravity-cli;

    context = {
      GEMINI = ./ai/context/GEMINI.md;
    };

    skills = ./ai/skills;
  };

  # Prevent 'global config.json not found' warning in antigravity-cli
  home.file.".gemini/config/config.json".text = builtins.toJSON {
    userSettings = {};
  };

  programs.github-copilot-cli.enable = true;

programs.yazi = {
    enable = true;
    enableZshIntegration = true;
    shellWrapperName = "y";

    extraPackages = with pkgs; [
      fzf
      ripgrep
      bat
      bash
    ];

    initLua = ''
      require("yafg"):setup({
        editor = "nvim",
        file_arg_format = "+{row} {file}",
      })
    '';

    settings = {
      manager = {
        # Yazi defaults (show_hidden, sort_by, sort_dir_first, show_symlink) removed
        linemode = "size";
      };
      preview = {
        max_width = 1000;
        max_height = 1000;
        image_filter = "lanczos3";
        image_quality = 90;
      };
    };

    plugins = {
      yafg = inputs.yafg-plugin;
    };

    keymap = {
      mgr.prepend_keymap = [
        # --- Búsqueda YAFG ---
        {
          on = [ "<C-f>" ];
          run = "plugin yafg";
          desc = "Fuzzy grep (yafg)";
        }
        
        # --- pegar imagen del portapapeles ---
        {
          on = [ "p" "i" ];
          run = "shell 'xclip -selection clipboard -t image/png -o > \"imagen_$(date +%y%m%d_%h%m%s).png\"' --confirm";
          desc = "pegar imagen del portapapeles (x11)";
        }
        
        # --- abrir ghostty en esta carpeta ---
        {
          on = [ "o" "t" ];
          run = "shell 'ghostty &' --confirm";
          desc = "abrir ghostty aquí";
        }

        # --- extraer archivo con xarchiver ---
        {
          on = [ "e" "x" ];
          run = "shell 'xarchiver -x \"$1\"' --confirm";
          desc = "extraer archivo con xarchiver";
        }
        
        # --- comprimir archivo con xarchiver ---
        {
          on = [ "c" "x" ];
          run = "shell 'xarchiver -c \"$1\"' --confirm";
          desc = "comprimir archivo con xarchiver";
        }
      ];
    };
  };

    programs.mangohud = {
    enable = true;

    settings = {
      fps = true;
      frametime = true;
      gpu_stats = true;
      cpu_stats = true;
      ram = true;
      vram = true;
      temperature = true;
    };
  };

  programs.vesktop.enable = true;

programs.anki = {
  enable = true;
  profiles.Main = {
    sync = {
      url = "https://sync.ankiweb.net/";
      username = "lucas.cirille@gmail.com";
      keyFile = osConfig.sops.secrets."anki_password".path;
    };
  };
};

  programs.prismlauncher.enable = true;

  programs.lutris = {
    enable = true;

    # Share system Steam package to avoid duplicate instances and conflicts
    steamPackage = osConfig.programs.steam.package;

    # Declarative Proton and Wine runners
    protonPackages = with pkgs; [
      proton-ge-bin
    ];
    winePackages = [
      wineRunner
    ];

    # Default wine runner
    defaultWinePackage = wineRunner;

    # Tools, store dependencies, and utilities inside Lutris PATH and FHS sandbox
    extraPackages = with pkgs; [
      # Performance & overlay tools
      mangohud
      gamemode
      gamescope
      umu-launcher

      # Wine & Windows compatibility utilities
      winetricks
      cabextract
      p7zip
      unzip
      wget
      curl

      # Store integrations & authentication helpers
      samba         # Provides ntlm_auth for Epic Games Store, EA App, and Battle.net
      legendary-gl  # Epic Games Store open-source CLI
      gogdl         # GOG downloader CLI
      innoextract   # Unpacks GOG and Inno Setup Windows installers directly
    ];
  };

  programs.mpv.enable = true;
  programs.feh.enable = true;
  programs.cava.enable = true;

programs.gh = {
    enable = true;

    # Allows HTTPS git operations (like flake inputs) to use your gh auth token
    gitCredentialHelper = {
      enable = true;
      hosts = [
        "https://github.com"
        "https://gist.github.com"
      ];
    };

    settings = {
      # Matches your programs.ssh "github.com" port 443 config
      git_protocol = "ssh";
      prompt = "enabled";
      editor = "nvim";

      aliases = {
        co = "pr checkout";
        pv = "pr view";
        pc = "pr create";
        rv = "repo view --web";
      };
    };
  };

  stylix.targets.rofi.enable = false;
  stylix.targets.feh.enable = false;

  programs.keepassxc.enable = true;

xdg.configFile."workmux/config.yaml".text = ''
  nerdfont: true
  worktree_dir: ~/.workmux/{project}
  merge_strategy: rebase
  base_branch: auto
  mode: session
  default_session: main

  agent: agy

  windows:
    - name: agente
      panes:
        - command: <agent>
          focus: true
    - name: terminal
      panes:
        - command: zsh
'';

xdg.configFile."stylix/colors.json".text = builtins.toJSON {
  base00 = config.lib.stylix.colors.withHashtag.base00; # Default Background
  base01 = config.lib.stylix.colors.withHashtag.base01; # Lighter Background (Status bar, etc)
  base02 = config.lib.stylix.colors.withHashtag.base02; # Selection Background
  base03 = config.lib.stylix.colors.withHashtag.base03; # Comments, Invisibles
  base04 = config.lib.stylix.colors.withHashtag.base04; # Dark Foreground
  base05 = config.lib.stylix.colors.withHashtag.base05; # Default Foreground
  base06 = config.lib.stylix.colors.withHashtag.base06; # Light Foreground
  base07 = config.lib.stylix.colors.withHashtag.base07; # Light Background
  base08 = config.lib.stylix.colors.withHashtag.base08; # Variables, XML Tags, Markup Red (Critical)
  base09 = config.lib.stylix.colors.withHashtag.base09; # Integers, Boolean, Constants, Orange
  base0A = config.lib.stylix.colors.withHashtag.base0A; # Classes, Search Text, Yellow (Warning)
  base0B = config.lib.stylix.colors.withHashtag.base0B; # Strings, Inherited Class, Green (Ok)
  base0C = config.lib.stylix.colors.withHashtag.base0C; # Support, Regular Expressions, Cyan
  base0D = config.lib.stylix.colors.withHashtag.base0D; # Functions, Methods, Accent Blue
  base0E = config.lib.stylix.colors.withHashtag.base0E; # Keywords, Storage, Magenta
  base0F = config.lib.stylix.colors.withHashtag.base0F; # Deprecated, Brown/Other
  image  = config.stylix.image;
};

  # Export Stylix colors to a Rofi-readable file
  xdg.configFile."rofi/colors.rasi".text = ''
    * {
      bg: #${config.lib.stylix.colors.base00};
      bg-alt: #${config.lib.stylix.colors.base01};
      fg: #${config.lib.stylix.colors.base05};
      accent: #${config.lib.stylix.colors.base0D};
      urgent: #${config.lib.stylix.colors.base08};
    }
  '';

programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    settings = {
      "*" = {
        SendEnv = "LANG LC_*";
      };

      "github.com" = {
        HostName = "ssh.github.com";
        Port = 443;
        User = "git";
        AddressFamily = "inet";
        IdentityFile = "~/.ssh/id_ed25519";
        IdentitiesOnly = true;
      };
    };
  };

  programs.fastfetch.enable = true;
  programs.lazydocker.enable = true;

  programs.hermes-agent = {
      enable = true;
      desktop.enable = true;
  };


services.hermes-agent = {
    enable = true;
    gateway.enable = true;
    backend.mode = "serve"; 
    backend.port = 9119;


    hermesHomeFiles."SOUL.md" = builtins.readFile ./ai/context/SOUL.md;

    mcpServers = {
      "filesystem" = {
        command = "${pkgs.nodejs}/bin/npx";
        args = [ "-y" "@modelcontextprotocol/server-filesystem" "/home/${username}" ];
      };
    };
    
    settings = {
      model = {
        default = "openrouter/free";
        provider = "openrouter";
        base_url = "https://openrouter.ai/api/v1";
        extra_body = {
          reasoning = { effort = "none"; };
        };
      };
      fallback_model = {
        model = "gemini-2.5-flash";
        provider = "gemini";
        base_url = "https://generativelanguage.googleapis.com/v1beta";
      };
      terminal = {
        cwd = ".";
      };
      kanban = {
        dispatch_in_gateway = true;
        dispatch_interval_seconds = 10;
      };
      browser = {
        backend = "local";
        headless = false;
      };
      toolsets = [ "all" ];
      computer_use = {
        native_wayland = false;
        permission_mode = "standard";
      };
      
      # Moved inside `settings`
      skills = {
        bundled.enable = true;
        optional = [ "creative/archify" ];
        external_dirs = [
          "${inputs.mattpocock-skills}"
          "${inputs.openmontage-skill}"
          "${./ai/skills}"
        ];
      };
    };

    extraPackages = with pkgs; [
      inputs.cua.packages.${pkgs.stdenv.hostPlatform.system}.cua-driver
      uv        
      chromium  
      xdg-utils
      nodejs_22
      xdotool
      xclip
      maim
      ffmpeg
      gnumake
    ];

    environmentFiles = [
      osConfig.sops.secrets."ai_models".path
    ];
  };



    # Configure the Ollama service
  services.ollama = {
    enable = true;
    # This specifically grabs the Vulkan-compiled version instead of ROCm or CPU
    package = pkgs.ollama-vulkan; 
  };

services.linux-wallpaperengine = {
  enable = true;
  wallpapers = [
    {
      monitor = if osConfig.networking.hostName == "laptop" then "eDP-1" else "HDMI-1"; 

      scaling = "fill";   # Options: "stretch", "fit", "fill", or "default"

      wallpaperId = builtins.readFile ./assets/wallpaper-id.txt; 

      extraOptions = [ "--volume=100" ];
      
      # Using the native module options you found!
      audio = {
        processing = false; # Disables audio reactive features (--no-audio-processing)
        automute = false;   # Prevents pipewire sync dropping (--noautomute), if you want to keep audio reactive features make it sure that have the wireplumber.extraConfig:
    #   Warning: it cost battery
    #     wireplumber.extraConfig = {
    #   "10-disable-suspend" = {
    #     "monitor.alsa.rules" = [
    #       {
    #         matches = [
    #           { "node.name" = "~alsa_output.*"; }
    #         ];
    #         actions = {
    #           update-props = {
    #             "session.suspend-timeout-seconds" = 0;
    #           };
    #         };
    #       }
    #     ];
    #   };
    # };
      silent = false;      # This completely mutes the wallpaper!
      };
    }
  ];
};





systemd.user.services.linux-wallpaperengine = {
  Unit = {
    # Force Systemd to wait for PipeWire and WirePlumber to be fully active
    After = [ "graphical-session.target" "pipewire.service" "wireplumber.service" ];
    Wants = [ "pipewire.service" "wireplumber.service" ];
  };
  Service = {
    # Optional: If your specific Intel audio hardware still takes a physical 
    # second to wake up after WirePlumber starts, you can enforce a strict 
    # pre-launch delay natively in Systemd instead of Qtile.
    ExecStartPre = "${pkgs.coreutils}/bin/sleep 2";

    # PREVIENE LA CREACIÓN DE ARCHIVOS CORE BASURA DURANTE EL APAGADO/REINICIO
    LimitCORE = 0;
  };
};

services.blueman-applet.enable = true;

services.gnome-keyring = {
    enable = true;
    components = [ "pkcs11" "secrets" ];
  };

  services.flameshot.enable = true;
  services.playerctld.enable = true;

  programs.ghostty = {
    enable = true;
    settings = {
      # The -A flag means "Attach to 'main' if it exists, otherwise create it"
      command = "tmux new-session -A -s main";

      # We use a double backslash here so Nix outputs it as \x00
      keybind = "ctrl+space=text:\\x00";

      # Performance & Startup
      scrollback-limit = 10000000;

      # Visuals & Compositing (zero transparency/blur overhead)
      background-opacity = 1.0;
      background-blur = 0;

      # Minimalism (no window decorations or tabs)
      window-decoration = false;
      gtk-tabs-location = "hidden";
      window-padding-x = 0;
      window-padding-y = 0;
      window-padding-balance = false;
    };
  };
  stylix.targets.ghostty.enable = false;

  programs.zathura = {
    enable = true;
    options."selection-clipboard" = "clipboard";
  };

  # Configure virt-manager default connection URI via dconf
  dconf.settings = {
    "org/virt-manager/virt-manager/connections" = {
      autoconnect = [ "qemu:///system" ];
      uris = [ "qemu:///system" ];
    };
    "org/gnome/desktop/interface" = {
      color-scheme = "prefer-dark";
    };
  "org/blueman/plugins/powermanager" = {
    auto-power-on = false;
  };
  };

  programs.btop.enable = true;

  home.stateVersion = "25.11";

  gtk = {
    enable = true;

    iconTheme = {
      name = "Papirus-Dark";
      package = pkgs.papirus-icon-theme;
    };

    cursorTheme = {
      name = "Bibata-Modern-Classic";
      package = pkgs.bibata-cursors;
      size = 24;
    };

    gtk3.extraConfig = {
      gtk-application-prefer-dark-theme = 1;
    };

    gtk4.extraConfig = {
      gtk-application-prefer-dark-theme = 1;
    };

  };

  xdg.configFile."qtile".source = config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/config/qtile";
  xdg.configFile."nvim".source = config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/config/nvim";
  xdg.configFile."rofi/config.rasi".source = config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/config/rofi/config.rasi";


  xdg.configFile."flameshot/flameshot.ini".text = ''
    [General]
    showStartupLaunchMessage=false
  '';

  # --- Accesos Directos Personalizados ---
  xdg.desktopEntries = {
    bloodhound = {
      name = "BloodHound";
      genericName = "Active Directory Analyzer";
      exec = "BloodHound";
      terminal = false;
      categories = [
        "Network"
        "Security"
      ];
      comment = "Analizador de rutas de ataque con grafos";
    };
  };

xdg.mimeApps = {
    enable = true;
    defaultApplications = {
      "image/png" = [ "nsxiv.desktop" ];
      "image/jpeg" = [ "nsxiv.desktop" ];
      "image/gif" = [ "nsxiv.desktop" ];
      "video/mp4" = [ "mpv.desktop" ];
      "video/mkv" = [ "mpv.desktop" ];
      "video/x-matroska" = [ "mpv.desktop" ];
      "video/webm" = [ "mpv.desktop" ];
      "video/quicktime" = [ "mpv.desktop" ];
      "video/x-msvideo" = [ "mpv.desktop" ];
      "video/avi" = [ "mpv.desktop" ];

      # PDFs & PostScript
      "application/pdf" = [ "org.pwmt.zathura.desktop" ];
      "application/postscript" = [ "org.pwmt.zathura.desktop" ];

      # E-books & Comics
      "application/epub+zip" = [ "com.github.johnfactotum.Foliate.desktop" ];
      "application/x-mobipocket-ebook" = [ "com.github.johnfactotum.Foliate.desktop" ];
      "application/vnd.amazon.ebook" = [ "com.github.johnfactotum.Foliate.desktop" ];
      "application/vnd.comicbook+zip" = [ "com.github.johnfactotum.Foliate.desktop" ];

      # Archivos comprimidos (Xarchiver)
      "application/zip" = [ "xarchiver.desktop" ];
      "application/vnd.rar" = [ "xarchiver.desktop" ];
      "application/x-rar" = [ "xarchiver.desktop" ];
      "application/x-rar-compressed" = [ "xarchiver.desktop" ];
      "application/x-7z-compressed" = [ "xarchiver.desktop" ];
      "application/x-tar" = [ "xarchiver.desktop" ];
      "application/gzip" = [ "xarchiver.desktop" ];
      "application/x-bzip2" = [ "xarchiver.desktop" ];
      "application/x-xz" = [ "xarchiver.desktop" ];
      "application/x-compressed-tar" = [ "xarchiver.desktop" ];
    };
  };




programs.obsidian = {
  enable = true;

  vaults.notes = {
    target = "Documents/second_brain";
  };

  defaultSettings = {
    app = {
      alwaysUpdateLinks = true;
      spellcheck = true;
      vimMode = true;
    };

    corePlugins = [
      "backlink"
      "bookmarks"
      "command-palette"
      "daily-notes"
      "file-explorer"
      "global-search"
      "outgoing-link"
      "page-preview"
      "switcher"
      "tag-pane"
      "templates"
      "word-count"
    ];

    cssSnippets = [
      {
        name = "font-size";
        text = ''
          .markdown-source-view,
          .markdown-preview-view {
            font-size: 18px;
          }
        '';
      }
    ];
  };
};

  programs.git = {
    enable = true;
    settings = {
      user = {
        name = "Lucas Cirille";
        email = "lucas.cirille@gmail.com";
        signingkey = "~/.ssh/id_ed25519.pub";
      };
      gpg = {
        format = "ssh";
      };
      commit = {
        gpgsign = true;
      };
      init = {
        defaultBranch = "main";
      };
    };
    extraConfig = {
      merge = {
        conflictStyle = "zdiff3"; # Muestra OURS, BASE (ancestro) y THEIRS
        tool = "nvimdiff";
      };
      mergetool = {
        keepBackup = false; # Evita que Git deje archivos .orig basura
        prompt = false;
      };
      rerere = {
        enabled = true; # Recuerda cómo resolviste conflictos previos
        autoupdate = true; # Stagea automáticamente si rerere lo resolvió
      };
      diff = {
        algorithm = "histogram"; # Diffs más limpios al mover bloques de código
      };
    };
  };
  programs.delta = {
    enable = true;
    enableGitIntegration = true;
    options = {
      navigate = true;
      line-numbers = true;
      syntax-theme = "Catppuccin-mocha";
    };
  };

  programs.lazygit = {
    enable = true;
    settings = {
      os = {
        # Cuando presionás 'e' en LazyGit, abre el archivo en Neovim en la línea exacta
        edit = "nvim {{filename}}";
        editAtLine = "nvim +{{line}} {{filename}}";
      };
      gui = {
        theme = {
          activeBorderColor = [
            "#89b4fa"
            "bold"
          ];
          inactiveBorderColor = [ "#6c7086" ];
        };
      };
      git = {
        # Nueva sintaxis de LazyGit
        diffRenderers = [
          {
            colorArg = "always";
            command = "delta --dark --paging=never";
          }
        ];
        merging = {
          args = "--no-ff";
        };
      };
    };
  };

  programs.vscode = {
    enable = true;
    package = pkgs.vscode.override {
      commandLineArgs = "--password-store=gnome-libsecret";
    };

    profiles.default.extensions = with pkgs.vscode-extensions; [
      jnoortheen.nix-ide
      dracula-theme.theme-dracula
      vscodevim.vim
    ];

    profiles.default.userSettings = {
      "editor.formatOnSave" = true;
      "nix.enableLanguageServer" = true;
      "nix.serverPath" = "nil";
    };
  };


programs.tmux = {
    enable = true;
    mouse = true;
    baseIndex = 1;
    keyMode = "vi";
    terminal = "screen-256color";
    prefix = "C-a";
    escapeTime = 0;
    historyLimit = 1000000;

    plugins = with pkgs.tmuxPlugins; [
      sensible
      yank
      resurrect
      continuum
      tmux-thumbs
      tmux-fzf
      fzf-tmux-url
      
      # Custom build for floax directly from GitHub
      (mkTmuxPlugin {
        pluginName = "floax";
        version = "unstable-2024";
        src = pkgs.fetchFromGitHub {
          owner = "omerxx";
          repo = "tmux-floax";
          rev = "main";
          hash = "sha256-9Hb9dn2qHF6KcIhtogvycX3Z0MoQrLPLCzZXtjGlPHw="; # Put your real hash here
        };
      })
    ];

    extraConfig = ''
      # Terminal overrides (True Color Support)
      set-option -sa terminal-features ',xterm-256color:RGB'
      set-option -g terminal-overrides ',xterm-256color:RGB'
      set -g default-terminal "''${TERM}"

      # Core behavior
      set -g detach-on-destroy off
      set -g renumber-windows on
      set -g set-clipboard on
      set -g status-position bottom

      # --- STYLIX THEME (Exact layout matching the image) ---
      set-option -g status-bg default
      set-option -g status-left-length 100
      set-option -g status-right-length 100

      # Left: Session name
      set-option -g status-left "#[fg=#${config.lib.stylix.colors.base0B},bg=default]#[fg=#${config.lib.stylix.colors.base00},bg=#${config.lib.stylix.colors.base0B},bold] 󰄛 #S #[fg=#${config.lib.stylix.colors.base0B},bg=default] "

      # Inactive windows
      set-window-option -g window-status-format "#[fg=#${config.lib.stylix.colors.base03},bg=default] #[fg=#${config.lib.stylix.colors.base05},bg=#${config.lib.stylix.colors.base03}] #W #I #[fg=#${config.lib.stylix.colors.base03},bg=default]"

      # Active window
      set-window-option -g window-status-current-format "#[fg=#${config.lib.stylix.colors.base0D},bg=default] #[fg=#${config.lib.stylix.colors.base00},bg=#${config.lib.stylix.colors.base0D},bold] #W #I #[fg=#${config.lib.stylix.colors.base0D},bg=default]"
      
      # Null separator to keep pills tightly packed
      set-window-option -g window-status-separator ""

      # Right: Directory and Time
      set-option -g status-right "#[fg=#${config.lib.stylix.colors.base0E},bg=default]#[fg=#${config.lib.stylix.colors.base00},bg=#${config.lib.stylix.colors.base0E},bold]  #{b:pane_current_path} #[fg=#${config.lib.stylix.colors.base0E},bg=default] #[fg=#${config.lib.stylix.colors.base0C},bg=default]#[fg=#${config.lib.stylix.colors.base00},bg=#${config.lib.stylix.colors.base0C},bold] 󰃰 %H:%M #[fg=#${config.lib.stylix.colors.base0C},bg=default] "

      # Pane borders
      set -g pane-active-border-style "fg=#${config.lib.stylix.colors.base0D},bg=default"
      set -g pane-border-style "fg=#${config.lib.stylix.colors.base03},bg=default"

      # --- FLOAX CONFIG ---
      set -g @floax-width '80%'
      set -g @floax-height '80%'
      set -g @floax-border-color '#${config.lib.stylix.colors.base0D}'
      set -g @floax-text-color '#${config.lib.stylix.colors.base05}'
      set -g @floax-bind 'p'
      set -g @floax-change-path 'true'
      
      # --- SESH CONFIG ---
      bind-key "o" run-shell "sesh connect \"$(
        sesh list --icons | fzf-tmux -p 75%,85% \
          --no-sort --ansi --border-label ' sesh ' --prompt '⚡  ' \
          --header '  ^a all ^t tmux ^g configs ^x zoxide ^d tmux kill ^f find ^e dotfiles' \
          --bind 'tab:down,btab:up' \
          --bind 'ctrl-a:change-prompt(⚡  )+reload(sesh list --icons)' \
          --bind 'ctrl-t:change-prompt(🪟  )+reload(sesh list -t --icons)' \
          --bind 'ctrl-g:change-prompt(⚙️  )+reload(sesh list -c --icons)' \
          --bind 'ctrl-x:change-prompt(📁  )+reload(sesh list -z --icons)' \
          --bind 'ctrl-f:change-prompt(🔎  )+reload(fd -H -d 2 -t d -E .Trash . ~)' \
          --bind 'ctrl-d:execute(tmux kill-session -t {2..})+change-prompt(⚡  )+reload(sesh list --icons)' \
          --bind 'ctrl-e:execute(sesh connect ~/.dotfiles)+abort'
      )\""

      # Integrations
      set -g @continuum-restore 'on'
      set -g @resurrect-strategy-nvim 'session'

      # --- FZF URL ---
      set -g @fzf-url-fzf-options '-p 60%,30% --prompt="   " --border-label=" Open URL "'
      set -g @fzf-url-history-limit '2000'

    # --- CUSTOM KEYBINDINGS ---
      # Navegación entre paneles estilo Vim
      bind h select-pane -L
      bind j select-pane -D
      bind k select-pane -U
      bind l select-pane -R

      # Swap windows left and right with Shift+H and Shift+L
      bind -r H swap-window -t -1 \; select-window -t -1
      bind -r L swap-window -t +1 \; select-window -t +1

      # Swap panes down and up with Shift+J and Shift+K
      bind -r J swap-pane -D
      bind -r K swap-pane -U

      # Abrir nuevas ventanas y splits en el directorio actual
      bind c new-window -c "#{pane_current_path}"
      bind '"' split-window -v -c "#{pane_current_path}"
      bind % split-window -h -c "#{pane_current_path}"

      # Vim-style pane resizing
      bind -r -T prefix , resize-pane -L 20
      bind -r -T prefix . resize-pane -R 20
      bind -r -T prefix - resize-pane -D 7
      bind -r -T prefix = resize-pane -U 7

      # Instant jump to dotfiles
      bind . run-shell "sesh connect ~/.dotfiles"
    '';
};

programs.zsh = {
      enable = true;
      oh-my-zsh = {
        enable = true;
        plugins = [
          "git"
          "sudo"
        ];
        theme = "robbyrussell";
      };


      shellAliases = {
        btw = "echo i use nixos, btw";
        nop = "nh clean all --keep 5";
        nv = "nvim";
        better-sops = "sudo SOPS_AGE_KEY=$(sudo ${pkgs.ssh-to-age}/bin/ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key) SOPS_EDITOR=${pkgs.neovim}/bin/nvim ${pkgs.sops}/bin/sops";
      };
      enableCompletion = true;
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;
    };

  programs.starship = {
    enable = true;
    enableZshIntegration = true;

    settings = {
      format = "$directory$git_branch$git_status$cmd_duration$line_break$character";

      # Directory
      directory = {
        style = "bold blue";
        truncation_length = 3;
        truncate_to_repo = true;
      };

      # Git branch
      git_branch = {
        symbol = " ";
        style = "bold green";
      };

      # Git status (very useful)
      git_status = {
        style = "yellow";
      };

      # Command duration (only shows if slow)
      cmd_duration = {
        min_time = 500;
        format = "⏱ [$duration](bold yellow) ";
      };

      # Prompt character
      character = {
        success_symbol = "[➜](bold green)";
        error_symbol = "[➜](bold red)";
      };
    };
  };

  # --- User Space Hardening ---
  # --- Phase 5: Cryptographic Identity ---
  programs.gpg = {
    enable = true;
    settings = {
      no-emit-version = true;
      no-comments = true;
      keyid-format = "0xlong";
      with-fingerprint = true;
      personal-cipher-preferences = "AES256 AES192 AES";
      personal-digest-preferences = "SHA512 SHA384 SHA256";
    };
  };

  # Enable the GPG agent and use it for SSH authentication
  services.gpg-agent = {
    enable = true;
    enableSshSupport = true;
    # Cache passwords in memory for a short time (e.g., 30 mins)
    defaultCacheTtl = 1800;
    maxCacheTtl = 7200;
    pinentry = {
      package = pkgs.pinentry-qt;
    };
  };


programs.chromium = {
  enable = true;
  
  # WHY CHROMIUM? Home Manager's `programs.brave` module is incomplete and silently deletes
  # the nativeMessagingHosts block during the build. By using the robust Chromium module 
  # but setting the package to Brave, we trick HM into properly generating the file.

  package = pkgs.brave;

  commandLineArgs = [
    "--ozone-platform-hint=auto"
    "--password-store=gnome-libsecret"
    "--no-default-browser-check"
    "--disable-breakpad" 
    "--disable-sync" 
    "--no-pings"
  ];
  
  # This generates the JSON file required for the browser to talk to KeePassXC.
  # Because we used `programs.chromium`, it gets placed in ~/.config/chromium/.
  # NixOS maintains a custom patch for Brave that tells it to look in this Chromium
  # folder as a fallback, which bridges the gap perfectly.
  nativeMessagingHosts = [
    (pkgs.writeTextFile {
      name = "keepassxc-brave-manifest";
      destination = "/etc/chromium/native-messaging-hosts/org.keepassxc.keepassxc_browser.json";
      text = builtins.toJSON {
        name = "org.keepassxc.keepassxc_browser";
        description = "KeePassXC integration with native messaging support";
        
        # Maps dynamically to your system's exact KeePassXC Nix store path
        path = "${pkgs.keepassxc}/bin/keepassxc-proxy";
        type = "stdio";
        allowed_origins = [
          "chrome-extension://oboonakemofpalcgghocfoadofidjkkk/"
        ];
      };
    })
  ];
};



  services.dunst = {
    enable = true;
    settings = {
      global = {
        width = 300;
        height = 200;
        origin = "top-right";
        offset = "20x20";
        corner_radius = 10;
        frame_width = 2;
        padding = 15;
        horizontal_padding = 15;
        separator_height = 2;
        frame_color = "#61afef";
        mouse_left_click = "do_action, close_current";
        # Optional: Use middle click to open a context menu if multiple actions exist
        mouse_middle_click = "context, close_current";
      };

      urgency_normal = {
        timeout = 5;
      };

      "volume_bar" = {
        stack_tag = "volume";
        summary = "Volume";
        history_ignore = "yes";
        alignment = "center";
      };

    };
  };

xdg.configFile."Thunar/uca.xml".text = ''
    <?xml version="1.0" encoding="UTF-8"?>
    <actions>
      <!-- Acción 1: Abrir Ghostty -->
      <action>
        <icon>utilities-terminal</icon>
        <name>Abrir Terminal Aquí</name>
        <submenu></submenu>
        <unique-id>ghostty-open-here</unique-id>
        <command>ghostty --working-directory="%f"</command>
        <description>Abrir Ghostty en este directorio</description>
        <range></range>
        <patterns>*</patterns>
        <directories/>
      </action>

      <!-- Acción 2: Pegar Imagen Corregido -->
      <action>
        <icon>edit-paste</icon>
        <name>Pegar Imagen del Portapapeles</name>
        <submenu></submenu>
        <unique-id>paste-image-clipboard</unique-id>
        <!-- Cambiamos a %f sin comillas. Thunar pondrá las comillas y pasará la ruta exacta -->
        <command>${thunarPasteImage}/bin/thunar-paste-image %f</command>
        <description>Guarda la imagen del portapapeles como archivo PNG</description>
        <range></range>
        <patterns>*</patterns>
        <directories/>
        <image-files/>
        <other-files/>
        <text-files/>
      </action>

      <!-- Acción 3: Copiar Ruta Absoluta (Ideal para desarrollo) -->
      <action>
        <icon>edit-copy</icon>
        <name>Copiar Ruta al Portapapeles</name>
        <submenu></submenu>
        <unique-id>copy-path-clipboard</unique-id>
        <command>sh -c 'echo -n "%f" | ${pkgs.xclip}/bin/xclip -selection clipboard'</command>
        <description>Copia la ruta completa de este archivo/carpeta</description>
        <range></range>
        <patterns>*</patterns>
        <directories/>
        <image-files/>
        <other-files/>
        <text-files/>
      </action>

      <!-- Acción 4: Editar archivo de sistema como Root -->
      <action>
        <icon>dialog-password</icon>
        <name>Editar como Root (Neovim)</name>
        <submenu></submenu>
        <unique-id>edit-as-root</unique-id>
        <command>ghostty -e sh -c 'sudoedit "%f"'</command>
        <description>Edita el archivo usando permisos de administrador</description>
        <range></range>
        <patterns>*</patterns>
        <text-files/>
        <other-files/>
      </action>
  '';


  systemd.user.services.hermes-agent = {
    Service = {
      # Assuming you are on X11 or XWayland. 
      # You can verify your display variable by running `echo $DISPLAY` in your terminal.
      Environment = [ 
        "DISPLAY=:0" 
        # "WAYLAND_DISPLAY=wayland-0" # Uncomment and adjust if using native Wayland later

        # Required for audio and general user session access:
        "XDG_RUNTIME_DIR=/run/user/1000"
      ];
    };
  };

systemd.user.services.keepassxc = {
  Unit = {
    Description = "KeePassXC password manager daemon";
    After = [ "graphical-session.target" ];
  };
  Service = {
    # Keep the sleep just in case your compositor takes a moment to settle
    ExecStartPre = "${pkgs.coreutils}/bin/sleep 2";
    ExecStart = "${pkgs.keepassxc}/bin/keepassxc --minimized /home/${username}/Passwords.kdbx";
    Restart = "on-failure";
  };
  Install = {
    WantedBy = [ "graphical-session.target" ];
  };
};

  systemd.user.services.coredump-notifier = {
    Unit = {
      Description = "Desktop notifications for process crashes logged by systemd-coredump";
      After = [ "graphical-session.target" "dunst.service" ];
      Wants = [ "dunst.service" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = pkgs.writeShellScript "coredump-notifier" ''
        last_key=""
        ${pkgs.systemd}/bin/journalctl --follow --lines=0 \
          MESSAGE_ID=fc2e22bc6ee647b6b90729ab34a250b1 \
          MESSAGE_ID=5aadd8e954dc4b1a8c954d63fd9e1137 \
          --output=json | while IFS= read -r line; do
          IFS=$'\t' read -r comm pid sig < <(
            printf '%s\n' "$line" | ${pkgs.jq}/bin/jq -r '[
              (.COREDUMP_COMM // "unknown"),
              (.COREDUMP_PID // "?"),
              (.COREDUMP_SIGNAL_NAME // .COREDUMP_SIGNAL // "?")
            ] | @tsv'
          )

          key="$comm:$pid"
          if [ "$key" = "$last_key" ]; then
            continue
          fi
          last_key="$key"

          ${pkgs.libnotify}/bin/notify-send \
            -a "System Crash" \
            -u critical \
            -i dialog-error \
            "Crash: $comm" \
            "$(printf 'PID: %s | Signal: %s\nVer detalles: coredumpctl list' "$pid" "$sig")"
        done
      '';
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install = {
      WantedBy = [ "graphical-session.target" ];
    };
  };

  systemd.user.services.free-games-claimer = {
    Unit = {
      Description = "Free Games Claimer one-shot job";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.podman}/bin/podman run --rm -v ${config.home.homeDirectory}/Containers/free-games-claimer/data:/fgc/data -e TZ=America/Argentina/Buenos_Aires -e RUN_ON_STARTUP=2 -e CLAIM_CMD='epic-games.js; gog.js; prime-gaming.js' ghcr.io/feldorn/free-games-claimer:latest";
    };
  };

  systemd.user.timers.free-games-claimer = {
    Unit = {
      Description = "Run Free Games Claimer every Thursday at 17:00";
    };
    Timer = {
      OnCalendar = "Thu *-*-* 17:00:00";
      Persistent = true;
    };
    Install = {
      WantedBy = [ "timers.target" ];
    };
  };

}

