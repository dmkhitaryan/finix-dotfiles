{
  config,
  pkgs,
  lib,
  wrappers,
  base,
  sources,
  ...
}: let
  wrappers = import ../../wrappers {
    inherit pkgs;
    hostName = config.networking.hostName;
    wireplumber = config.programs.wireplumber.package;
    udevPkg = pkgs.libudev-zero;
  };
  libva-v4l2-request = pkgs.callPackage ../../packages/libva-v4l2-request {};
  endcord = pkgs.callPackage ../../packages/endcord {};
  makoCustom = pkgs.callPackage ../../packages/mako {};
  tack-master = (pkgs.callPackage "${sources.tack}/nix/package.nix" {}).overrideAttrs (old: {
    nativeBuildInputs = (old.nativeBuildInputs or []) ++ [pkgs.pkg-config];
    buildInputs = (old.buildInputs or []) ++ [pkgs.zstd];
  });
  nh-master = (pkgs.callPackage "${sources.nh}/package.nix" {}).overrideAttrs (old: {
    doCheck = false;
    nativeBuildInputs = lib.filter (p: (p.name or "") != "cargo-nextest-hook.sh") old.nativeBuildInputs;
  });

  # The nixpkgs source path as plain text: no closure dependency.
  # Kept alive by the gcroot rule below instead.
  nixpkgsLock = (builtins.fromJSON (builtins.readFile ../../.tack/pins.lock.json)).nixpkgs;

  nnn-foot = pkgs.makeDesktopItem {
    name = "nnn-foot";
    desktopName = "nnn (foot)";
    exec = "foot -T nnn nnn %f";
    terminal = false;
    mimeTypes = ["inode/directory"];
    noDisplay = true;
  };

  xdg-open = pkgs.writeScriptBin "xdg-open" ''
    #!${pkgs.busybox}/bin/ash

    printf '%s\n' "$@" >> /tmp/xdg-open.args
    ls -l "$1" >> /tmp/xdg-open.args 2>&1
    file "$1" >> /tmp/xdg-open.args 2>&1

    exec ${lib.getExe pkgs.handlr-regex} open "$@"
  '';

  monsw = pkgs.writeScriptBin "monsw" ''
    #!${pkgs.busybox}/bin/ash
    PATH=${lib.makeBinPath [pkgs.jq pkgs.libnotify]}:$PATH
    ${builtins.readFile ../../wrappers/mango/monsw}
  '';

  flakeRegistry = builtins.toFile "flake-registry.json" (
    builtins.toJSON {
      version = 2;

      flakes = [
        {
          from = {
            type = "indirect";
            id = "nixpkgs";
          };

          to = {
            type = "tarball";
            inherit (nixpkgsLock) url narHash;
          };
        }
      ];
    }
  );

  # https://github.com/emersion/xdg-desktop-portal-wlr/issues/395 still helps it seems.
  xdg-desktop-portal-wlr = pkgs.xdg-desktop-portal-wlr.overrideAttrs (old: {
    postPatch =
      (old.postPatch or "")
      + ''
        substituteInPlace include/pipewire_screencast.h \
          --replace-fail '#define XDPW_PWR_BUFFERS 2' \
                         '#define XDPW_PWR_BUFFERS 4' \
          --replace-fail '#define XDPW_PWR_BUFFERS_MIN 2' \
                         '#define XDPW_PWR_BUFFERS_MIN 4'
      '';
  });

  mangoAutologin = pkgs.writeScriptBin "mango-autologin" ''
    #!${pkgs.busybox}/bin/ash
    exec ${wrappers.mango.session}
  '';

  start-webcamera = pkgs.writeScriptBin "start-webcamera" ''
    #!${pkgs.busybox}/bin/ash
    exec ${config.providers.privileges.command} -n \
      ${lib.getExe' pkgs.kmod "modprobe"} apple_isp
  '';

  start-pipewire = pkgs.writeScriptBin "start-pipewire" ''
    #!${pkgs.busybox}/bin/ash
    export ALSA_CONFIG_UCM2="${pkgs.alsa-ucm-conf-asahi}/share/alsa/ucm2"

    /run/wrappers/bin/doas -n \
      /run/current-system/sw/bin/initctl cond clear usr/audio

    pkill -u "$USER" -x pipewire-pulse 2>/dev/null || true
    pkill -u "$USER" -x wireplumber 2>/dev/null || true
    pkill -u "$USER" -x pipewire 2>/dev/null || true

    sleep 0.1

    pkill -KILL -u "$USER" -x pipewire-pulse 2>/dev/null || true
    pkill -KILL -u "$USER" -x wireplumber 2>/dev/null || true
    pkill -KILL -u "$USER" -x pipewire 2>/dev/null || true

    # Pin the audio stack to the E-cores (CPUs 0-1, mask 0x3).
    taskset 0x3 /run/current-system/sw/bin/pipewire &

    until [ -S "$XDG_RUNTIME_DIR/pipewire-0" ]; do
      sleep 0.05
    done

    taskset 0x3 /run/current-system/sw/bin/wireplumber &
    taskset 0x3 /run/current-system/sw/bin/pipewire-pulse &

    until wpctl status -n 2>/dev/null \
      | grep -qE 'alsa_output\..*\[vol:'
    do
      sleep 0.2
    done

    /run/wrappers/bin/doas -n \
      /run/current-system/sw/bin/initctl cond set usr/audio
  '';

  send-volume-notif = pkgs.writeScriptBin "send-volume-notif" ''
    #!${pkgs.busybox}/bin/ash

    wpctl set-volume --limit 1.5 @DEFAULT_AUDIO_SINK@ "$1"

    set -- $(wpctl get-volume @DEFAULT_AUDIO_SINK@)
    volume=$2

    volume=''${volume%%.*}''${volume#*.}
    volume=''${volume#0}
    volume=''${volume#0}

    bar=$volume
    [ "$bar" -gt 100 ] && bar=100

    notify-send -c device -h string:x-dunst-stack-tag:volume \
      -h int:value:"$bar" "Volume" "Volume set to: $volume%"
  '';

  send-brightness-notif = pkgs.writeScriptBin "send-brightness-notif" ''
    #!${pkgs.busybox}/bin/ash

    brightnessctl set "$1"
    brightness=$(brightnessctl get -P)
    notify-send -c device -h string:x-dunst-stack-tag:brightness \
      -h int:value:"$brightness" "Brightness" "Brightness set to: $brightness%"
  '';

  termfilechooser = pkgs.xdg-desktop-portal-termfilechooser.overrideAttrs (old: {
    nativeBuildInputs =
      (old.nativeBuildInputs or [])
      ++ [
        pkgs.makeWrapper
      ];

    postInstall =
      (old.postInstall or "")
      + ''
        wrapProgram \
          "$out/share/xdg-desktop-portal-termfilechooser/nnn-wrapper.sh" \
          --prefix PATH : ${
          lib.makeBinPath [
            pkgs.nnn
            pkgs.busybox
          ]
        }

        mkdir -p "$out/etc/xdg/xdg-desktop-portal-termfilechooser"

        cat > "$out/etc/xdg/xdg-desktop-portal-termfilechooser/config" <<EOF
        [filechooser]
        cmd=$out/share/xdg-desktop-portal-termfilechooser/nnn-wrapper.sh
        default_dir=\$HOME
        env=TERMCMD=foot -T nnn-filechooser
        open_mode=suggested
        save_mode=last
        EOF
      '';
  });

  oo7-server-fix = pkgs.oo7-server.overrideAttrs (old: {
    postPatch = ''
      		substituteInPlace src/capability.rs \
      		  --replace-fail 'MlockAllFlags::CURRENT | MlockAllFlags::FUTURE' \
      		  				 'MlockAllFlags::CURRENT | MlockAllFlags::FUTURE | MlockAllFlags::ONFAULT'
    '';
  });

  mesaAsahi =
    (pkgs.mesa.override {
      vulkanDrivers = ["asahi"];

      galliumDrivers = [
        "asahi"
        "llvmpipe"
      ];

      vulkanLayers = [
        "device-select"
      ];

      eglPlatforms = [
        "wayland"
      ];

      enablePatentEncumberedCodecs = false;
      withValgrind = false;

      udev = pkgs.libudev-zero;
    }).overrideAttrs
    (old: {
      buildInputs = builtins.filter (
        p:
          !(
            lib.isDerivation p
            && builtins.elem (lib.getName p) [
              "libx11"
              "libxext"
              "libxxf86vm"
              "libxcb"
              "libxshmfence"
              "libxrandr"
              "libxfixes"
              "libxrender"
              "xorgproto"
            ]
          )
      ) (old.buildInputs or []);

      mesonFlags =
        map (
          flag:
            if lib.hasPrefix "-Dtools=" flag
            then "-Dtools="
            else if lib.hasPrefix "-Dintel-rt=" flag
            then "-Dintel-rt=disabled"
            else if lib.hasPrefix "-Dteflon=" flag
            then "-Dteflon=false"
            else if lib.hasPrefix "-Dgallium-rusticl=" flag
            then "-Dgallium-rusticl=false"
            else if lib.hasPrefix "-Dgallium-extra-hud=" flag
            then "-Dgallium-extra-hud=false"
            else flag
        ) (lib.filter (flag: !(lib.hasPrefix "-Dgallium-rusticl-enable-drivers=" flag)) old.mesonFlags)
        ++ [
          "-Dgallium-va=disabled"
          "-Dglx=disabled"
          "-Dxlib-lease=disabled"
        ];

      postInstall =
        (old.postInstall or "")
        + ''
          rm -rf "$opencl/etc/OpenCL"
          mkdir -p "$spirv2dxil" "$opencl"
        '';

      postFixup =
        lib.replaceStrings
        ["$out/lib/libgallium*.so $opencl/lib/libRusticlOpenCL.so"]
        ["$out/lib/libgallium*.so"]
        (old.postFixup or "");
    });

  rtkitMusl = pkgs.rtkit.overrideAttrs (old: {
    postPatch =
      (old.postPatch or "")
      + lib.optionalString pkgs.stdenv.hostPlatform.isMusl ''
              substituteInPlace rtkit-daemon.c \
                --replace-fail \
                  '#include <sys/resource.h>' \
                  '#include <sys/resource.h>
        #include <sys/syscall.h>

        #define sched_getscheduler(pid) \
          syscall(SYS_sched_getscheduler, (pid))
        #define sched_setscheduler(pid, policy, param) \
          syscall(SYS_sched_setscheduler, (pid), (policy), (param))'
      '';
  });

  # rpmalloc for musl programs (patches/musl-preload-file.patch).
  muslPreload = pkgs.writeText "ld-musl-aarch64.preload" ''
    ${pkgs.rpmalloc}/lib/librpmalloc.so
  '';
in {
  imports = [
    ./hardware-configuration.nix
    ./apple-silicon-support
    ../../modules/security/wrappers
    ../../modules/environment/etc
    ../../modules/environment/path
    ../../packages/limine-install
  ];

  disabledModules = [
    # Only the units: the options in its default.nix are kept.
    "${base}/modules/security/wrappers/providers.services.nix"
    "${base}/modules/environment/etc" # Forks less on boot.
    "${base}/modules/environment/path"
  ];

  # PID 1.
  init.finit.enable = true;

  # In flake setups, vendor directory must be set explicitly.
  hardware.asahi.enable = true;
  hardware.asahi.peripheralFirmwareDirectory = /boot/vendorfw;

  # Dbus is built without systemd, so it never sends READY=1: wait for its socket instead.
  providers.services.units.dbus.type.service.readiness = lib.mkForce [
    {waitFor.socket.path = "/run/dbus/system_bus_socket";}
  ];

  providers.services.tmpfiles.rules = [
    {
      path = "/var/lib/lastlog";
      type.directory.mode = "0755";
    }
    {
      path = "/nix/var/nix/builds";
      type.directory = {
        mode = "0755";
        user = "root";
        group = "root";
      };
    }
  ];

  # The sysfs files appear when their drivers probe.
  providers.services.units.battery-charge-limit = {
    description = "Set battery limit (to 80%)";
    requires = config.providers.devices.lib.upTo "coldplugged";
    type.oneshot.command = pkgs.writeScript "battery-charge-limit" ''
      #!${pkgs.busybox}/bin/ash

      path=/sys/class/power_supply/macsmc-battery/charge_control_end_threshold

      while [ ! -e "$path" ]; do
        ${pkgs.busybox}/bin/sleep 0.1
      done

      echo 80 > "$path"
    '';
  };

  providers.services.units.enable-backlight = {
    description = "Enable keyboard backlight";
    requires = config.providers.devices.lib.upTo "coldplugged";
    type.oneshot.command = pkgs.writeScript "enable-backlight" ''
      #!${pkgs.busybox}/bin/ash

      path=/sys/class/leds/kbd_backlight/brightness

      while [ ! -e "$path" ]; do
        ${pkgs.busybox}/bin/sleep 0.1
      done

      # leds-pwm applies its default state (off) right after creating the file.
      until [ "$(${pkgs.busybox}/bin/cat "$path")" = 200 ]; do
        echo 200 > "$path"
        ${pkgs.busybox}/bin/sleep 0.2
      done
    '';
  };

  # After greetd is up; like finit's `!` prefix, nothing restarts it when greetd does.
  providers.services.units.bluetooth-late = {
    requires = ["greetd"];
    type.oneshot.command = "${lib.getExe' pkgs.kmod "modprobe"} hci_bcm4377";
  };

  i18n = {
    defaultLocale = "C.UTF-8";
    glibcLocales = null;
  };

  services.nix-daemon = {
    enable = true;
    package = pkgs.nixVersions.git;
    settings = {
      allow-import-from-derivation = false;
      auto-optimise-store = true;
      connect-timeout = 5;
      fallback = true;
      keep-outputs = true;
      build-dir = "/nix/var/nix/builds";
      flake-registry = flakeRegistry;
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      max-jobs = "auto";
      cores = 0;
      log-lines = 50;
      max-silent-time = 3600;
      nix-path = "";
      trusted-users = [
        "root"
        "@wheel"
      ];
      warn-dirty = "false";
      # Same preload in builds; the store path pulls rpmalloc in.
      extra-sandbox-paths = ["/etc/ld-musl-aarch64.preload=${muslPreload}"];
    };
  };

  boot.loader.efi.canTouchEfiVariables = false;

  boot.kernelParams = [
    "appledrm.show_notch=1"
    "appledrm.unstable_edid=0" # HDMI EDID times out, delays card2.
    "zswap.enabled=1"
    "zswap.max_pool_percent=20"
  ];

  boot.kernelPatches = [
    # ~20% battery boost on M1 Pro!
    {
      name = "apple-use-pmp";
      patch = ../../patches/apple-use-pmp.patch;
    }

    {
      name = "appledrm-hdmi-timeout";
      patch = ../../patches/appledrm-hdmi-timeout.patch; # HDMI held up card2 for 2s.
    }
  ];
  boot.initrd.kernelModules = lib.mkForce [
    "mux_apple_display_crossbar"
  ];

  # greetd needs the display: appledrm probes in stage 2.
  providers.services.units.dev-dri-card2 = {
    description = "the display's DRM node";
    requires = config.providers.devices.lib.upTo "coldplugged";
    type.oneshot.command = toString (pkgs.writeScript "wait-dev-dri-card2" ''
      #!${pkgs.busybox}/bin/ash
      ${pkgs.busybox}/bin/timeout 30 ${config.providers.services.lib.waitFor.path "/dev/dri/card2"} || true
    '');
  };
  providers.services.units.greetd.requires = ["dev-dri-card2"];

  # Coldplug only queues events, and switch_root kills a modprobe mid-probe (tps6598x, spi-hid).
  providers.services.initrd.units.mdevd-settle = {
    description = "wait for coldplug's module loads";
    requires = ["mdevd-coldplug"];
    type.oneshot.command = toString (pkgs.writeScript "mdevd-settle" ''
      #!/bin/sh
      timeout 10 sh -c 'while pidof modprobe || { sleep 0.1; pidof modprobe; }; do sleep 0.05; done' >/dev/null || true
    '');
  };
  # The root mount, and so switch_root, wait for this.
  providers.devices.initrdSettled = lib.mkForce ["mdevd-settle"];

  xdg.portal = {
    enable = true;
    #package = xdg-desktop-portal-rdmaless;
    portals = [
      pkgs.xdg-desktop-portal-gtk
      xdg-desktop-portal-wlr
      pkgs.oo7-portal
      termfilechooser
    ];
  };

  programs = {
    coreutils.package = pkgs.busybox;

    limine = {
      enable = false;
      settings.editor_enabled = true; # Disable on systems that need security
      maxGenerations = 5;
    };

    pipewire = {
      enable = true;
      alsa.enable = true;
      package = pkgs.pipewire;
      packages = [pkgs.asahi-audio];

      settings = {
        "node.rules" = [
          {
            matches = [
              {"node.name" = "audio_effect.j314-convolver";}
              {"node.name" = "effect_output.j314-convolver";}
            ];

            actions = {
              "update-props" = {
                "node.pause-on-idle" = false;
                "session.suspend-timeout-seconds" = 0;
              };
            };
          }
        ];
      };
    };
    tuigreet.enable = true;
    brightnessctl.enable = true;
    wireplumber.enable = true;
    #wireplumber.package = pkgs.wireplumber;
    doas.enable = true;
    modprobe.blacklist = [
      "apple_isp"
      "hci_bcm4377"
    ];
  };

  services.dbus.packages = [
    pkgs.dconf
    oo7-server-fix
  ];

  fonts.fontconfig = {
    enable = true;
    defaultFonts = {
      serif = ["Iosevka"];
      sansSerif = ["Iosevka"];
      monospace = ["Cozette"];
    };
  };

  fonts.packages = [
    pkgs.cozette
    pkgs.nerd-fonts.symbols-only
    pkgs.wqy_microhei
    pkgs.noto-fonts-color-emoji
  ];

  services = {
    openssh.enable = true;
    polkit.enable = true;
    polkit.package = lib.mkForce pkgs.polkit;
    anacron.enable = true;
    sysklogd.enable = true;
    dbus.enable = true;
    dbus.package = pkgs.dbus;
    getty.enable = true;
    mdevd.enable = true;
    mdevd.nlgroups = 4;
    greetd.settings.initial_session = {
      user = "jagerroni";
      command = lib.getExe mangoAutologin;
    };
    dhcpcd.enable = true;
    iwd.enable = true;
    seatd.enable = true;
    rtkit.enable = true;
    rtkit.package = rtkitMusl;
    # https://github.com/finix-community/finix/blob/37c6c49aac1ba686fc7b4def599e6a0a7e3ef0bc/modules/services/rtkit/default.nix#L42-L44
    rtkit.extraGroups = [config.services.seatd.group];

    bluetooth = {
      enable = true;
      settings = {
        General = {
          ControllerMode = "bredr";
          JustWorksRepairing = "always";
        };
      };
    };

    mdevd.hotplugRules = lib.mkMerge [
      # Run ahead of 'generic MODALIAS' (order 250).
      (lib.mkOrder 249 ''
        $MODALIAS=of:.*pmgr-pwrstate.* 0:0 660
        $MODALIAS=of:.*t6000-dart.* 0:0 660
      '')

      (lib.mkAfter ''
        SUBSYSTEM=input;.* root:input 660
        SUBSYSTEM=sound;.* root:audio 660
        SUBSYSTEM=media;.* root:video 660
      '')

      # Force Apple DRM mode to actually be ready before greetd (auto)login.
      ''
        card[0-9] root:video 660 =dri/
      ''
    ];
  };

  networking.hostName = "necomac";
  time.timeZone = "Asia/Yerevan";

  users.users.jagerroni = {
    isNormalUser = true;
    description = "nya~";
    extraGroups = [
      "wheel"
      "video"
      "rtkit"
      "input"
      "render"
      "audio"
      "pipewire"
      config.services.seatd.group
    ];
    packages = [];
    shell = lib.getExe pkgs.yash;
  };

  hardware.graphics.enable = true;
  hardware.graphics.package = mesaAsahi;
  hardware.graphics.extraPackages = [libva-v4l2-request];
  hardware.firmware = [pkgs.avd-fw];

  environment.etc."finit.d/speakersafetyd.conf".text = ''
    service speakersafetyd {
      description = "Apple Silicon Speaker Safety Interlock Daemon"
      command = "${pkgs.speakersafetyd}/bin/speakersafetyd -c ${pkgs.speakersafetyd}/share/speakersafetyd"
      runlevel = "2345"
      conditions = { "usr/audio" }
    }
  '';

  environment.etc."syslog.conf".source = pkgs.writeText "syslog.conf" ''
    auth,authpriv.*          /var/log/auth.log
    *.*;auth,authpriv.none  -/var/log/syslog
    kern.*                  -/var/log/kern.log
    *.=emerg                *

    secure_mode 1
    rotate_size 5M
    rotate_count 5

    include /etc/syslog.d/*.conf
  '';

  environment.pathsToLink = [
    "/share/wireplumber"
    "/share/icons"
    "/share/mime"
  ];

  # harmonix has no cgroup options (harmonix's own is just readiness, runlevel and PATH).
  # Thanks for the suggestion, BestInfinity.
  environment.etc."finit.conf".source = lib.mkForce (pkgs.writeText "finit.conf" ''
    readiness = "none"
    environment {
      PATH = "${lib.makeBinPath [
      config.programs.coreutils.package
      # harmonix's finit build, with its plugin path
      (import "${base}/modules/init/finit/package.nix" {inherit config pkgs lib;})
      # required by finit on shutdown
      pkgs.util-linux.mount
      # for finit log rotation
      pkgs.gzip
    ]}"
    }

    cgroup init {
      cpuset.cpus = "0-9"
    }
    cgroup system {
      cpuset.cpus = "0-9"
      cpu.weight = 100
    }
    cgroup user {
      cpuset.cpus = "0-9"
      cpu.weight = 200
    }
    # E-cores.
    cgroup background {
      cpuset.cpus = "0-1"
      cpu.weight = 20
    }
    # P-cores.
    cgroup performance {
      cpuset.cpus = "2-9"
      cpu.weight = 100
    }
  '');

  # Restrict nix-daemon to P-cores only.
  providers.services.units.nix-daemon.type.service.command = lib.mkForce (toString (pkgs.writeScript "nix-daemon" ''
    #!${pkgs.busybox}/bin/ash
    cg=/sys/fs/cgroup/performance/nix-daemon
    mkdir -p "$cg"
    echo 1048576 > "$cg/pids.max"
    echo $$ > "$cg/cgroup.procs"
    exec ${config.services.nix-daemon.package}/bin/nix-daemon --daemon
  ''));

  environment.etc."ld-musl-aarch64.preload".source = muslPreload;

  environment.etc."xdg/xdg-desktop-portal/mango-portals.conf".text = ''
    [preferred]
    default=wlr;gtk;
    org.freedesktop.impl.portal.Screenshot=wlr;
    org.freedesktop.impl.portal.ScreenCast=wlr;
    org.freedesktop.impl.portal.Secret=oo7-portal;
    org.freedesktop.impl.portal.FileChooser=termfilechooser;
  '';

  environment.etc."xdg/xdg-desktop-portal-wlr/config".text = ''
    [screencast]
    chooser_type=dmenu
    chooser_cmd=fuzzel --dmenu --prompt="Share: "
  '';

  providers.scheduler.backend = "anacron";
  providers.bootloader.backend = "limine-sh";
  providers.privileges.rules = [
    {
      users = ["jagerroni"];
      groups = [];
      runAs = "root";
      requirePassword = false;
      command = "/run/current-system/sw/bin/initctl";
      args = [
        "cond"
        "set"
        "usr/audio"
      ];
    }
    {
      users = ["jagerroni"];
      groups = [];
      runAs = "root";
      requirePassword = false;
      command = "/run/current-system/sw/bin/initctl";
      args = [
        "cond"
        "clear"
        "usr/audio"
      ];
    }
    {
      users = ["jagerroni"];
      groups = [];
      runAs = "root";
      requirePassword = false;
      command = "/run/current-system/sw/bin/initctl";
      args = [
        "cond"
        "clear"
        "usr/audio"
      ];
    }
    {
      users = ["jagerroni"];
      runAs = "root";
      requirePassword = false;
      command = lib.getExe' pkgs.kmod "modprobe";
      args = ["apple_isp"];
    }
    {
      users = ["jagerroni"];
      groups = [];
      runAs = "root";
      requirePassword = false;
      command = "poweroff";
    }
    {
      users = ["jagerroni"];
      groups = [];
      runAs = "root";
      requirePassword = false;
      command = "reboot";
    }
    {
      users = ["jagerroni"];
      groups = [];
      runAs = "root";
      requirePassword = false;
      command = "initctl";
      args = ["suspend"];
    }
  ];
  environment.shells = [pkgs.yash];
  environment.variables.LANGUAGE = "en_GB:en";
  environment.variables.LV2_PATH = lib.makeSearchPath "lib/lv2" [
    # All needed for sound on Asahi Linux.
    pkgs.triforce-lv2
    pkgs.bankstown-lv2
    pkgs.lsp-plugins
  ];

  security.pam.environment.NH_FILE.default = "/home/jagerroni/dotfiles/fi.nix";
  security.pam.environment.NH_ATTRP.default = "finixConfigurations.necomac";
  security.pam.environment.NIX_PATH.default = "nixpkgs=flake:nixpkgs";
  security.pam.environment.MOZ_DISABLE_RDD_SANDBOX.default = "1";
  security.pam.environment.GC_INITIAL_HEAP_SIZE.default = "4G";

  security.pam.environment.XCURSOR_PATH.default = [
    "@{HOME}/.icons"
    "@{HOME}/.local/share/icons"
    "@{HOME}/.local/state/nix/profile/share/icons"
    "@{HOME}/.nix-profile/share/icons"
    "/etc/profiles/per-user/@{PAM_USER}/share/icons"
    "/run/current-system/sw/share/icons"
  ];

  security.wrappers.oo7-daemon = {
    owner = "root";
    group = "root";
    capabilities = "cap_ipc_lock=ep";
    source = "${oo7-server-fix}/libexec/oo7-daemon";
  };

  security.pam.services.greetd.text = lib.mkForce ''
    # Account management.
    account required pam_unix.so # unix (order 10900)

    # Authentication management.
    auth sufficient pam_unix.so likeauth nullok try_first_pass # unix (order 12800)
    auth required pam_deny.so # deny (order 13600)

    # Password management.
    password sufficient pam_unix.so nullok yescrypt # unix (order 10200)

    # Session management.
    session required pam_env.so conffile=/etc/security/pam_env.conf readenv=0 # env (order 10100)
    session required pam_unix.so # unix (order 10200)
    session required pam_loginuid.so # loginuid (order 10300)
    session required pam_limits.so conf=/etc/security/limits.conf

    session optional ${pkgs.util-linux.lastlog}/lib/security/pam_lastlog2.so silent
    session optional ${pkgs.pam_rundir}/lib/security/pam_rundir.so
  '';

  security.pam.services.login.text = lib.mkForce ''
    # Account management.
    account required pam_unix.so # unix (order 10900)

    # Authentication management.
    auth optional pam_unix.so likeauth nullok # unix-early (order 11500)
    auth sufficient pam_unix.so likeauth nullok try_first_pass # unix (order 12800)
    auth required pam_deny.so # deny (order 13600)

    # Password management.
    password sufficient pam_unix.so nullok yescrypt # unix (order 10200)

    # Session management.
    session required pam_env.so conffile=/etc/security/pam_env.conf readenv=0 # env (order 10100)
    session required pam_unix.so # unix (order 10200)
    session required pam_loginuid.so # loginuid (order 10300)
    session required pam_limits.so conf=/etc/security/limits.conf

    session optional ${pkgs.util-linux.lastlog}/lib/security/pam_lastlog2.so silent

    ${lib.optionalString config.services.elogind.enable "session optional ${pkgs.elogind}/lib/security/pam_elogind.so"}
    ${lib.optionalString config.services.seatd.enable "session optional ${pkgs.pam_rundir}/lib/security/pam_rundir.so"}
  '';

  environment.extraSetup = ''
    if [ -w $out/share/mime ] && [ -d $out/share/mime/packages ]; then
      XDG_DATA_DIRS=$out/share \
        PKGSYSTEM_ENABLE_FSYNC=0 \
        ${pkgs.buildPackages.shared-mime-info}/bin/update-mime-database \
          -V $out/share/mime > /dev/null
    fi
  '';

  system.activation.path = lib.mkForce (
    map lib.getBin [
      config.programs.coreutils.package
      pkgs.getent
      pkgs.stdenv.cc.libc # nscd in update-users-groups.pl
      pkgs.shadow
      pkgs.nettools # needed for hostname
      pkgs.util-linux # needed for mount and mountpoint
    ]
  );

  environment.systemPackages =
    builtins.attrValues {
      inherit
        (pkgs)
        nil
        alejandra
        wget
        imv
        shared-mime-info
        gitMinimal
        iputils
        iwmenu
        iproute2
        libnotify
        stash-clipboard
        foot
        adwaita-icon-theme
        handlr-regex
        oo7-portal
        asahi-audio
        alsa-ucm-conf-asahi
        speakersafetyd
        triforce-lv2
        bankstown-lv2
        lsp-plugins
        swaybg
        dconf
        playerctl
        tree
        btop
        libarchive
        grim
        slurp
        microfetch
        nnn
        micro
        lazygit
        yash
        uutils-diffutils
        ;

      inherit
        monsw
        xdg-open
        makoCustom
        oo7-server-fix
        nnn-foot
        start-pipewire
        start-webcamera
        send-volume-notif
        send-brightness-notif
        tack-master
        nh-master
        ;
    }
    ++ [
      wrappers.fuzzel
      wrappers.firefox.firefox-musl
      wrappers.mango
    ];
}
