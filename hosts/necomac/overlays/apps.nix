final: prev: let
  sources = import ../../../.tack;
  inherit (prev) lib;
  inherit (import ./lib.nix lib) dropNamed replaceFlags addCflags testsOff;

  # Stock pkgs (glibc, no overlays) to use since it's build-time only.
  stock = import prev.path {localSystem = "aarch64-linux";};

  dummy = prev.runCommand "dummy-nix-tests-run" {} "mkdir -p $out";
  dummyTests = dummy // {tests.run = dummy;};

  dummyNixManual = prev.runCommand "nix-manual-disabled" {outputs = ["out" "man"];} ''
    mkdir -p "$out" "$man"
  '';

  smallRelease = old: {
    env =
      (old.env or {})
      // {
        CARGO_PROFILE_RELEASE_OPT_LEVEL = "z";
        CARGO_PROFILE_RELEASE_LTO = "thin";
        CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "1";
      };
  };
in {
  inherit (stock) wild;

  # Trying out https://github.com/mjansson/rpmalloc.
  rpmalloc = final.callPackage ../../../packages/rpmalloc {
    src = sources.rpmalloc;
    version = (lib.importJSON ../../../.tack/pins.lock.json).rpmalloc.version;
  };

  # 16K pages: THP is 32 MiB, eats extra memory.
  mimalloc = addCflags "-DMI_DEFAULT_ALLOW_THP=0" prev.mimalloc;

  finit = (addCflags "-include signal.h -include limits.h -Wno-error=implicit-function-declaration" prev.finit).overrideAttrs (old: {
    # For harmonix, reduce delay (1s -> 10ms).
    patches =
      (old.patches or [])
      ++ [
        ../../../patches/finit-bootstrap-delay.patch
      ];
  });

  # m1n1 builds its own bare-metal rustc, reuse cached.
  inherit (stock) m1n1;

  # Shader compilers for mesaAsahi, build-time only.
  mesaTools = stock.mesa.cross_tools;

  # Use the cached Perl.
  libxcrypt = prev.libxcrypt.overrideAttrs (old: {
    nativeBuildInputs = dropNamed ["perl"] (old.nativeBuildInputs or []) ++ [stock.perl];
  });

  # Musl has libintl built in.
  gnutls = prev.gnutls.override {
    gettext = null;
    withLeancrypto = false;
  };

  # PHP only runs at build time.
  lsp-plugins = prev.lsp-plugins.override {inherit (stock) php84;};

  # Stock's LLVM is cached.
  avd-fw = stock.callPackage ../../../packages/avd-fw {};

  # Fonts are libc-independent. so why build it?
  inherit (stock) dejavu_fonts;

  nixVersions =
    prev.nixVersions
    // {
      git = prev.nixVersions.git.overrideScope (_: old: {
        nix-util-tests = dummyTests;
        nix-store-tests = dummyTests;
        nix-expr-tests = dummyTests;
        nix-fetchers-tests = dummyTests;
        nix-flake-tests = dummyTests;
        nix-functional-tests = null;
        nix-manual = dummyNixManual;

        boost = final.boost193.override {enableIcu = false;};

        nix-store = old.nix-store.override {
          withAWS = false;
        };

        nix-util = addCflags "-Wno-error=sign-compare" (old.nix-util.overrideAttrs (oldAttrs: {
          postPatch =
            (oldAttrs.postPatch or "")
            + ''
              substituteInPlace unix/file-descriptor.cc \
                --replace-fail \
                  '#include <fcntl.h>' \
                  $'#include <fcntl.h>\n#include <sys/syscall.h>'
            '';
        }));
      });
    };

  nil =
    (prev.nil.override {
      nix = final.nixVersions.git;
    }).overrideAttrs
    (old:
      {
        env =
          old.env
          // {
            CARGO_PROFILE_RELEASE_LTO = "fat";
            CFG_DEFAULT_FORMATTER = lib.getExe final.alejandra;
          };
      }
      // testsOff);

  alejandra = prev.alejandra.overrideAttrs (old: {
    env = (old.env or {}) // {CARGO_PROFILE_RELEASE_LTO = "fat";};
  });

  oo7-portal = prev.oo7-portal.overrideAttrs smallRelease;
  uutils-diffutils = prev.uutils-diffutils.overrideAttrs smallRelease;

  # The wrapper puts gdb on PATH for nim-gdb.
  nim = prev.nim.overrideAttrs (old: {
    wrapperArgs =
      map (
        a:
          if lib.hasPrefix "--prefix PATH : " a && lib.hasInfix "gdb" a
          then "--prefix PATH : ${placeholder "out"}/bin"
          else a
      )
      old.wrapperArgs;

    postInstall =
      (old.postInstall or "")
      + "\n"
      + ''
        rm -f $out/bin/nim-gdb
      '';
  });

  btop = prev.btop.overrideAttrs (old: {
    patches = (old.patches or []) ++ [../../../patches/btop-init-order.patch];
  });

  chawan = prev.chawan.overrideAttrs (finalAttrs: _old: {
    version = "0.5.1";
    src = prev.fetchFromSourcehut {
      owner = "~bptato";
      repo = "chawan";
      tag = "v${finalAttrs.version}";
      hash = "sha256-inNywc8qc4dhvWT68BZWUTQtWmwhnZvp7nLDOzoqCno=";
    };
  });

  stash-clipboard = prev.stash-clipboard.overrideAttrs (old: {
    buildInputs = (old.buildInputs or []) ++ [final.sqlite];
  });

  venus-protocol = prev.venus-protocol.overrideAttrs (old: {
    mesonFlags = (old.mesonFlags or []) ++ ["-Dwerror=false"];
  });

  cups = prev.cups.override {
    enableSystemd = false;
  };

  zzz = prev.zzz.overrideAttrs (_old: {
    nativeBuildInputs = [];
    buildFlags = ["build-exec"];
    installTargets = ["install-conf" "install-exec"];
  });

  discordo =
    (prev.discordo.override {
      wl-clipboard = final.stash-clipboard;
    }).overrideAttrs (_old: {
      buildInputs = [];
      doCheck = false;
    });

  # Drop X11, fix udev to mdevd's.
  servo =
    (prev.servo.override {
      udev = final.libudev-zero;
    }).overrideAttrs (old: {
      buildInputs =
        dropNamed ["libx11" "gst-plugins-bad" "gst-plugins-ugly"] (old.buildInputs or [])
        ++ [final.gst_all_1.gst-libav];

      postFixup = ''
        mkdir -p $out/resources
        cp -r ./resources $out/

        wrapProgram $out/bin/servoshell \
          --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath [
          final.libxkbcommon
          final.vulkan-loader
          final.wayland
          final.libGL
        ]}
      '';
    });

  firefox-unwrapped =
    (prev.firefox-unwrapped.override {
      pkgsCross =
        prev.pkgsCross
        // {
          inherit (stock.pkgsCross) wasm32-wasip1;
        };
      enablePGO = false;
      enableDebugSymbols = false;
      enableLTO = false;

      withJACK = false;
      withSndio = false;
      withGSSAPI = false;
      enableLocation = false;
      enableDataReporting = false;

      wrapGAppsHook3 = final.wrapGAppsHook3.override {makeWrapper = final.makeShellWrapper;};
    }).overrideAttrs
    (old: {
      nativeBuildInputs =
        dropNamed ["nodejs" "nodejs-slim"] (old.nativeBuildInputs or [])
        ++ [stock.nodejs-slim];

      configureFlags =
        replaceFlags
        ["--with-onnx-runtime=" "--enable-default-toolkit="]
        [
          "--without-onnx-runtime"
          #"--without-wasm-sandboxed-libraries"
          "--enable-default-toolkit=cairo-gtk3-wayland-only"
          #"--disable-accessibility"
          "--enable-packed-relative-relocs"
          "--enable-linker=lld"
          "--disable-webdriver"
          "--disable-backgroundtasks"
          "--disable-bundled-fonts"
        ]
        (old.configureFlags or []);

      preConfigure =
        lib.concatStringsSep "\n"
        (lib.filter (l: !lib.hasInfix "LD_PRELOAD" l) (lib.splitString "\n" old.preConfigure));

      postPatch =
        (old.postPatch or "")
        + "\n"
        + ''
          sed -i '1i #include <cstdint>' third_party/parakeet.cpp/src/backend.hpp
          sed -i '/#include <linux\/prctl.h>/d' \
            third_party/libwebrtc/rtc_base/platform_thread_types.cc
          sed -i '/#include "BufferSurface.h"/a #include "WidgetUtilsGtk.h"' \
            widget/gtk/BufferSurface.cpp
          # Compress omni.ja, saves ~70 MB.
          substituteInPlace toolkit/moz.configure \
            --replace-fail '"JAR_COMPRESSION", "none"' '"JAR_COMPRESSION", "deflate"'
        '';
    });

  noto-fonts-color-emoji = final.stdenvNoCC.mkDerivation {
    pname = "noto-fonts-color-emoji";
    version = "2.051";

    src = final.fetchurl {
      url = "https://github.com/googlefonts/noto-emoji/raw/v2.051/fonts/NotoColorEmoji.ttf";
      hash = "sha256-cqY1yz0vNSTFFiDN3kBrIXIE6KagbGoJb/jtS1/W4ns=";
    };

    dontUnpack = true;

    installPhase = ''
      runHook preInstall
      install -Dm644 "$src" "$out/share/fonts/truetype/noto/NotoColorEmoji.ttf"
      runHook postInstall
    '';

    inherit (prev.noto-fonts-color-emoji) meta;
  };

  # Limit to scripts of choice over full Noto package.
  noto-fonts-extra = final.linkFarm "noto-fonts-extra" (lib.mapAttrs' (font: hash:
    lib.nameValuePair "share/fonts/noto/${font}.otf" (final.fetchurl {
      url = "https://raw.githubusercontent.com/notofonts/notofonts.github.io/noto-monthly-release-2026.12.01/fonts/${font}/unhinted/otf/${font}-Regular.otf";
      inherit hash;
    })) {
    NotoSansCanadianAboriginal = "sha256-+/dmQPVDznKBeC8hs4g2fXQS4DHKfndLM1b7b73pkRI=";
    NotoSansEgyptianHieroglyphs = "sha256-MjUXO3Za7VH3Xyrj36ejiK0zOlhOD66rgvhnBTQXb9M=";
    NotoSansOriya = "sha256-DcaP+EqnPQ/WoX0lthf+Uw+7ulCnLqRgfe/JHlg9pBQ=";
  });

  tack-master = (final.callPackage "${sources.tack}/nix/package.nix" {}).overrideAttrs (old: {
    nativeBuildInputs = (old.nativeBuildInputs or []) ++ [final.pkg-config];
    buildInputs = (old.buildInputs or []) ++ [final.zstd];
  });

  nh-master = (final.callPackage "${sources.nh}/package.nix" {}).overrideAttrs (old: {
    doCheck = false;
    nativeBuildInputs = lib.filter (p: (p.name or "") != "cargo-nextest-hook.sh") old.nativeBuildInputs;
  });

  nib-master =
    (final.callPackage "${sources.nib}/nix/package.nix" {
      withShellcheck = false; # Pulls in GHC.
    }).overrideAttrs (_old: {
      doCheck = false;
      #env = (old.env or {}) // {CARGO_PROFILE_RELEASE_LTO = "fat";};
    });

  # https://github.com/emersion/xdg-desktop-portal-wlr/issues/395 still helps it seems.
  xdg-desktop-portal-wlr = prev.xdg-desktop-portal-wlr.overrideAttrs (old: {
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

  xdg-desktop-portal-termfilechooser = prev.xdg-desktop-portal-termfilechooser.overrideAttrs (old: {
    nativeBuildInputs =
      (old.nativeBuildInputs or [])
      ++ [
        final.makeWrapper
      ];

    postInstall =
      (old.postInstall or "")
      + ''
        wrapProgram \
          "$out/share/xdg-desktop-portal-termfilechooser/nnn-wrapper.sh" \
          --prefix PATH : ${
          lib.makeBinPath [
            final.nnn
            final.busybox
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

  oo7-server = (prev.oo7-server.overrideAttrs smallRelease).overrideAttrs (_old: {
    postPatch = ''
      		substituteInPlace src/capability.rs \
      		  --replace-fail 'MlockAllFlags::CURRENT | MlockAllFlags::FUTURE' \
      		  				 'MlockAllFlags::CURRENT | MlockAllFlags::FUTURE | MlockAllFlags::ONFAULT'
    '';
  });

  mesaAsahi =
    (final.mesa.override {
      vulkanDrivers = ["asahi"];

      galliumDrivers = [
        "asahi"
      ];

      vulkanLayers = [
        "device-select"
      ];

      eglPlatforms = [
        "wayland"
      ];

      enablePatentEncumberedCodecs = false;
      withValgrind = false;

      udev = final.libudev-zero;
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
              # Only for LLVM.
              "clang-wrapper"
              "clang"
              "llvm"
              "mesa-libclc"
              "SPIRV-LLVM-Translator"
            ]
          )
      ) (old.buildInputs or []);

      nativeBuildInputs = old.nativeBuildInputs ++ [final.mesaTools];
      preConfigure = "";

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
        ) (lib.filter (flag:
            !(lib.any (p: lib.hasPrefix p flag) [
              "-Dgallium-rusticl-enable-drivers="
              "-Dclang-libdir="
              "-Dinstall-mesa-clc="
              "-Dinstall-precomp-compiler="
            ]))
          old.mesonFlags)
        ++ [
          "-Dgallium-va=disabled"
          "-Dglx=disabled"
          "-Dxlib-lease=disabled"
          "-Dllvm=disabled"
          "-Dmesa-clc=system"
          "-Dprecomp-compiler=system"
        ];

      postInstall =
        (old.postInstall or "")
        + ''
          rm -rf "$opencl/etc/OpenCL"
          mkdir -p "$spirv2dxil" "$opencl" "$cross_tools"
        '';

      postFixup =
        lib.replaceStrings
        ["$out/lib/libgallium*.so $opencl/lib/libRusticlOpenCL.so"]
        ["$out/lib/libgallium*.so"]
        (old.postFixup or "");
    });

  rtkit = prev.rtkit.overrideAttrs (old: {
    postPatch =
      (old.postPatch or "")
      + lib.optionalString final.stdenv.hostPlatform.isMusl ''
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
}
