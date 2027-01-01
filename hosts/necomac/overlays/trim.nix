final: prev: let
  inherit (prev) lib;
  inherit (import ./lib.nix lib) isClang dropNamed dropPkgs dropOutputs replaceFlags addCflags englishOnly useBasu noCheck testsOff;

  noDoc = replaceFlags ["-Ddoc="] ["-Ddoc=disabled"];

  # XML::Parser propagates libwww-perl, just slows down the compiles.
  xmlParser = final.perlPackages.XMLParser.overrideAttrs {
    propagatedBuildInputs = [];
    doCheck = false;
  };
  swapXmlParser = map (p:
    if lib.hasInfix "-XML-Parser-" (p.name or "")
    then xmlParser
    else p);

  # Build without gtk-doc: `flag` is the meson flag that turns its docs off.
  noGtkDoc = flag: old: {
    nativeBuildInputs = dropNamed ["gtk-doc"] (old.nativeBuildInputs or []);
    mesonFlags = replaceFlags [(lib.head (lib.splitString "=" flag) + "=")] [flag] (old.mesonFlags or []);
    outputs = dropOutputs ["devdoc"] (old.outputs or []);
  };

  pythonPackageOverrides = _: pyPrev: let
    noTests =
      testsOff
      // {
        checkInputs = [];
        nativeCheckInputs = [];
      };

    wrapBuilder = builder: args:
      if builtins.isFunction args
      then builder (finalAttrs: (args finalAttrs) // noTests)
      else builder (args // noTests);
  in {
    buildPythonPackage = wrapBuilder pyPrev.buildPythonPackage;
    buildPythonApplication = wrapBuilder pyPrev.buildPythonApplication;
  };

  mkCanberra = pkg:
    (pkg.override {
      gst_all_1 = final.gst_all_1;
      withSystemd = false;
      gtkSupport = false;
    }).overrideAttrs
    (old: {
      postConfigure =
        (old.postConfigure or "")
        + ''
          sed -i '/^finish_cmds=.*ldconfig -n .*libdir/c\finish_cmds=""' libtool
        '';
    });

  trimFftw = pkg:
    pkg.overrideAttrs (old: {
      nativeBuildInputs = dropNamed ["gfortran-wrapper"] (old.nativeBuildInputs or []);
      # LLVM's openmp drags python.
      buildInputs = dropNamed ["openmp"] (old.buildInputs or []);
      propagatedBuildInputs = dropNamed ["openmp"] (old.propagatedBuildInputs or []);
      configureFlags =
        lib.filter (f: f != "--enable-openmp") (old.configureFlags or [])
        ++ ["--disable-fortran"];
    });

  gsdSchemas = final.stdenvNoCC.mkDerivation {
    pname = "gnome-settings-daemon-gsettings-schemas-minimal";
    inherit (prev.gnome-settings-daemon) version src;

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall

      schemaDir="$out/share/gsettings-schemas/gnome-settings-daemon-gsettings-schemas-minimal/glib-2.0/schemas"
      mkdir -p "$schemaDir"

      cp data/org.gnome.settings-daemon.peripherals.gschema.xml.in \
        "$schemaDir/org.gnome.settings-daemon.peripherals.gschema.xml"

      cp data/org.gnome.settings-daemon.plugins.xsettings.gschema.xml.in \
        "$schemaDir/org.gnome.settings-daemon.plugins.xsettings.gschema.xml"

      runHook postInstall
    '';
  };
in {
  # No systemd/logind: basu for sd-bus, libudev-zero (mdevd) for udev.
  basu = prev.basu.overrideAttrs (old: {
    nativeBuildInputs = dropPkgs [prev.getent] old.nativeBuildInputs;

    postPatch =
      (old.postPatch or "")
      + ''
        substituteInPlace meson.build \
        --replace-fail \
          "        getent_result = run_command('getent', 'passwd', '65534')" \
          "        getent_result = run_command('false')"
      '';
  });

  libei = prev.libei.override {
    systemdLibs = final.basu;
  };

  mako =
    (prev.mako.override {
      systemdMinimal = final.basu;
    }).overrideAttrs
    {
      mesonFlags = ["-Dsd-bus-provider=basu"];
    };

  rtkit =
    (prev.rtkit.override {
      systemdLibs = final.basu;
    }).overrideAttrs
    (old: {
      mesonFlags = (old.mesonFlags or []) ++ [(lib.mesonEnable "libsystemd" false)];
    });

  xdg-desktop-portal-wlr =
    (prev.xdg-desktop-portal-wlr.override {
      systemdLibs = final.basu;
    }).overrideAttrs
    (old: {
      mesonFlags = useBasu (old.mesonFlags or []);
    });

  xdg-desktop-portal-termfilechooser =
    (prev.xdg-desktop-portal-termfilechooser.override {
      systemdLibs = final.basu;
    }).overrideAttrs
    (old: {
      mesonFlags = useBasu (old.mesonFlags or []);
    });

  xdg-desktop-portal =
    (prev.xdg-desktop-portal.override {
      enableGeoLocation = false;
      enableSystemd = false;
    }).overrideAttrs
    (old: {
      doCheck = false;
      buildInputs = dropNamed ["flatpak"] (old.buildInputs or []);
      mesonFlags = (old.mesonFlags or []) ++ ["-Dflatpak-interfaces=disabled"];
    });

  libgudev =
    (prev.libgudev.override {
      udev = prev.libudev-zero;
    }).overrideAttrs
    (old: {
      doCheck = false;
      mesonFlags = replaceFlags ["-Dtests="] ["-Dtests=disabled"] (old.mesonFlags or []);
      # clang doesn't take bare -export-dynamic.
      postPatch =
        (old.postPatch or "")
        + "\n" # Just in case so we don't remove it with formatting.
        + ''
          find . -name meson.build -exec \
            sed -i "s/'-export-dynamic'/'-Wl,--export-dynamic'/g" {} +
        '';
    });

  libusb1 = prev.libusb1.override {
    udev = prev.libudev-zero;
    withDocs = false;
  };

  libinput = prev.libinput.override {
    udev = prev.libudev-zero; # mdevd.
    wacomSupport = false;
  };

  wlroots = prev.wlroots.override {
    libinput = final.libinput;
  };

  bluez = prev.bluez.override {
    udev = prev.libudev-zero;
  };

  v4l-utils =
    (prev.v4l-utils.override {
      withGUI = false;
      withBPF = false;
      udev = prev.libudev-zero;
    }).overrideAttrs
    (old: {
      nativeBuildInputs = dropNamed ["doxygen"] old.nativeBuildInputs;
      mesonFlags = (old.mesonFlags or []) ++ ["-Ddoxygen-doc=disabled"];
      outputs = dropOutputs ["doc"] old.outputs;
    });

  libcamera =
    (prev.libcamera.override {
      udev = prev.libudev-zero;
    }).overrideAttrs
    (old: {
      nativeBuildInputs = dropNamed ["sphinx" "graphviz" "doxygen"] (old.nativeBuildInputs or []);
      buildInputs = dropNamed ["pybind11"] (old.buildInputs or []);
      mesonFlags = (old.mesonFlags or []) ++ ["-Dpycamera=disabled"];
    });

  seatd =
    (prev.seatd.override {
      systemdSupport = false;
    }).overrideAttrs (old: {
      # -Wsign-compare on musl with clang.
      mesonFlags = (old.mesonFlags or []) ++ ["-Dwerror=false"];
    });

  linux-pam =
    (prev.linux-pam.override {
      withLogind = false;
    }).overrideAttrs
    (old: {
      nativeBuildInputs = dropNamed ["w3m" "docbook-xsl-ns" "docbook5" "libxslt"] old.nativeBuildInputs;
      mesonFlags = (old.mesonFlags or []) ++ ["-Ddocs=disabled"];
      outputs = dropOutputs ["doc" "man"] old.outputs;
    });

  pam = final.linux-pam;

  procps = prev.procps.override {
    withSystemd = false;
  };

  util-linux = prev.util-linux.override {
    systemdSupport = false;
    translateManpages = false;
  };

  polkit =
    (prev.polkit.override {
      useSystemd = false;
      useConsoleKit = true;
      withIntrospection = false;
    }).overrideAttrs
    (old: {
      buildInputs = dropPkgs [prev.elogind] (old.buildInputs or []);
    });

  dbus =
    (prev.dbus.override {
      enableSystemd = false;
      x11Support = false;
    }).overrideAttrs (old: {
      # AppArmor is off in the kernel, and libapparmor doesn't build with clang.
      buildInputs = dropNamed ["libapparmor"] (old.buildInputs or []);
      mesonFlags = replaceFlags ["-Dapparmor="] ["-Dapparmor=disabled"] (old.mesonFlags or []);
    });

  at-spi2-core =
    (prev.at-spi2-core.override {
      systemdSupport = false;
    }).overrideAttrs (old: {
      buildInputs = dropNamed ["libx11" "libxtst" "libxi" "libxext"] (old.buildInputs or []);
      mesonFlags = (old.mesonFlags or []) ++ ["-Dx11=disabled"];
    });

  xwayland = prev.xwayland.overrideAttrs (old: {
    buildInputs = dropPkgs [prev.systemd] (old.buildInputs or []);
  });

  wireplumber =
    (prev.wireplumber.override {
      enableDocs = false;
      enableGI = false;
      pipewire = final.pipewire;
    }).overrideAttrs
    (old: {
      postPatch =
        (old.postPatch or "")
        + ''
          substituteInPlace po/meson.build \
            --replace-fail \
              "python_po = pymod.find_installation('python3')" \
              "python_po = pymod.find_installation('python3', required: false)"
        '';

      buildInputs = dropPkgs [prev.systemdLibs] (old.buildInputs or []);

      mesonFlags =
        replaceFlags
        ["-Dsystemd=" "-Dsystemd-system-service=" "-Dsystemd-system-unit-dir="]
        ["-Dsystemd-system-service=false" "-Dsystemd=disabled"]
        (old.mesonFlags or []);
    });

  pipewire =
    (prev.pipewire.override {
      enableSystemd = false;
      systemdLibs = null;

      ffadoSupport = false;
      rocSupport = false;
      zeroconfSupport = false;
      x11Support = false;

      udev = prev.libudev-zero;
      libdrm = final.libdrm;
    }).overrideAttrs
    (old: {
      doCheck = false;

      patches = (old.patches or []) ++ [../../../patches/pipewire-libudev_zero.patch];

      buildInputs = dropNamed ["modemmanager" "elogind" "libcamera" "libmysofa"] (old.buildInputs or []);
      nativeBuildInputs = dropNamed ["docutils" "doxygen" "graphviz"] (old.nativeBuildInputs or []);

      mesonFlags =
        replaceFlags
        [
          "-Ddocs="
          "-Dinstalled_tests="
          "-Dman="
          "-Dlogind="
          "-Dbluez5-backend-native-mm="
          "-Dlibcamera="
        ]
        [
          "-Ddocs=disabled"
          "-Dinstalled_tests=disabled"
          "-Dman=disabled"
          "-Dlogind=disabled"
          "-Dbluez5-backend-native-mm=disabled"
          "-Dlibcamera=disabled"
          "-Dlibmysofa=disabled"
        ]
        (old.mesonFlags or []);

      outputs = dropOutputs ["doc" "man" "installedTests"] (old.outputs or []);
    });

  cairo =
    (prev.cairo.override {
      x11Support = false;
    }).overrideAttrs
    (noGtkDoc "-Dgtk_doc=false");

  harfbuzz = prev.harfbuzz.overrideAttrs (noGtkDoc "-Ddocs=disabled");
  libpsl = prev.libpsl.overrideAttrs (noGtkDoc "-Ddocs=false");
  graphene = prev.graphene.override {withDocumentation = false;};

  playerctl = prev.playerctl.overrideAttrs (old: {
    nativeBuildInputs = dropNamed ["gtk-doc" "gobject-introspection-wrapped"] old.nativeBuildInputs;
    mesonFlags = replaceFlags ["-Dgtk-doc="] ["-Dgtk-doc=false" "-Dintrospection=false"] (old.mesonFlags or []);
  });

  libdbusmenu-gtk3 = prev.libdbusmenu-gtk3.overrideAttrs (old: {
    nativeBuildInputs = dropNamed ["vala" "gobject-introspection-wrapped"] old.nativeBuildInputs;
    configureFlags = old.configureFlags ++ ["--disable-introspection" "--disable-vala"];
  });

  pango = prev.pango.override {
    x11Support = false;
  };

  glib = englishOnly prev.glib;
  isocodes = englishOnly prev.isocodes;
  gsettings-desktop-schemas = englishOnly prev.gsettings-desktop-schemas;
  xkeyboard-config = englishOnly prev.xkeyboard-config;

  libheif = prev.libheif.overrideAttrs (old: {
    buildInputs = dropNamed ["x265"] old.buildInputs;
  });

  cozette = prev.cozette.overrideAttrs (old: {
    # Only keep CozetteVector w/  bold.
    postFixup =
      (old.postFixup or "")
      + ''
        find $out/share -type f ! -path '*/opentype/CozetteVector*' -delete
        find $out/share -type d -empty -delete
      '';
  });

  gtk3 = englishOnly (
    (prev.gtk3.override {
      x11Support = false;
      xineramaSupport = false;
      trackerSupport = false;
      libepoxy = final.libepoxy;
      gettext = null;
    }).overrideAttrs
    (noGtkDoc "-Dgtk_doc=false")
  );

  libglvnd = prev.libglvnd.overrideAttrs (old: {
    buildInputs = dropNamed ["libx11" "libxext" "xorgproto"] (old.buildInputs or []);
    configureFlags = (old.configureFlags or []) ++ ["--disable-x11" "--disable-glx"];
    # Upstream postFixup patches libGLX.so, but it's filtered out now.
    postFixup = "";
  });

  libepoxy = prev.libepoxy.overrideAttrs (old: {
    buildInputs = (old.buildInputs or []) ++ [final.libGL];
    doCheck = false;
    mesonFlags = replaceFlags ["-Degl=" "-Dtests="] ["-Degl=yes" "-Dtests=false"] (old.mesonFlags or []);
  });

  libxkbcommon = prev.libxkbcommon.overrideAttrs (old: {
    outputs = dropOutputs ["doc"] (old.outputs or []);
    nativeBuildInputs = dropNamed ["xvfb" "doxygen"] (old.nativeBuildInputs or []);
    buildInputs = dropNamed ["libxcb"] (old.buildInputs or []);
    mesonFlags =
      replaceFlags
      ["-Denable-docs=" "-Denable-x11=" "-Dx-locale-root="]
      ["-Denable-docs=false" "-Denable-x11=false"]
      (old.mesonFlags or []);
  });

  imv =
    (prev.imv.override {
      withWindowSystem = "wayland";
      # Much smaller than ICU.
      icu = final.libgrapheme;
    }).overrideAttrs (old: {
      # Man pages pull asciidoc (and thus python).
      nativeBuildInputs = dropNamed ["asciidoc"] (old.nativeBuildInputs or []);
      mesonFlags = replaceFlags ["-Dman="] ["-Dman=disabled" "-Dunicode=grapheme"] (old.mesonFlags or []);
      outputs = dropOutputs ["doc" "man"] (old.outputs or []);
    });

  # ICU is only for non-Gregorian repeat rules.
  libical = prev.libical.override {icu = null;};

  orc = prev.orc.override {
    buildDevDoc = false;
  };

  ninja = prev.ninja.override {
    buildDocs = false;
  };

  kmod = prev.kmod.override {
    withDevdoc = false;
  };

  wayland = prev.wayland.override {
    withDocumentation = false;
    withTests = false;
  };

  greetd = prev.greetd.overrideAttrs (old: {
    nativeBuildInputs = dropPkgs [prev.scdoc] (old.nativeBuildInputs or []);
    postInstall = "";
    # Lock pages on fault, or mlockall() populates rpmalloc's 256 MiB spans.
    postPatch =
      (old.postPatch or "")
      + ''
        substituteInPlace greetd/src/main.rs \
          --replace-fail 'MlockAllFlags::all()' \
                         'MlockAllFlags::all() | MlockAllFlags::from_bits_retain(libc::MCL_ONFAULT)'
      '';
  });

  libtiff = prev.libtiff.overrideAttrs (old: {
    nativeBuildInputs = dropNamed ["sphinx"] (old.nativeBuildInputs or []);
    outputs = dropOutputs ["doc" "man"] (old.outputs or []);
  });

  libjxl = prev.libjxl.overrideAttrs (old: {
    nativeBuildInputs = dropNamed ["asciidoc" "doxygen"] old.nativeBuildInputs;
    depsBuildBuild = dropNamed ["graphviz"] (old.depsBuildBuild or []);
    cmakeFlags = (old.cmakeFlags or []) ++ ["-DJPEGXL_ENABLE_DOXYGEN=OFF" "-DJPEGXL_ENABLE_MANPAGES=OFF"];
  });

  sord = prev.sord.overrideAttrs (old: {
    outputs = dropOutputs ["doc" "man"] (old.outputs or []);
    nativeBuildInputs = dropNamed ["doxygen"] (old.nativeBuildInputs or []);
    mesonFlags = (old.mesonFlags or []) ++ ["-Ddocs=disabled"];
  });

  flac = prev.flac.overrideAttrs (old: {
    outputs = dropOutputs ["doc"] old.outputs;
    nativeBuildInputs = dropNamed ["doxygen" "graphviz"] old.nativeBuildInputs;
    cmakeFlags = (old.cmakeFlags or []) ++ ["-DBUILD_DOCS=OFF"];
  });

  serd = prev.serd.overrideAttrs (old: {
    outputs = dropOutputs ["doc" "man"] (old.outputs or []);
    nativeBuildInputs = dropNamed ["doxygen" "mandoc" "sphinx" "sphinxygen"] (old.nativeBuildInputs or []);
    postPatch =
      (old.postPatch or "")
      + ''
        substituteInPlace meson.build \
          --replace-fail \
            "subdir('doc')" \
            "# subdir('doc')"
      '';
  });

  gst_all_1 = prev.gst_all_1.overrideScope (_: gstPrev: {
    gstreamer =
      (gstPrev.gstreamer.override {
        withRust = false;
        enableDocumentation = false;
      }).overrideAttrs (old: {
        postFixup =
          (old.postFixup or "")
          + ''
            rm -f $out/libexec/gstreamer-1.0/gst-plugins-doc-cache-generator
          '';
      });

    gst-plugins-base = gstPrev.gst-plugins-base.override {
      enableDocumentation = false;
      enableX11 = false;
    };

    gst-libav = gstPrev.gst-libav.overrideAttrs (old: {
      mesonFlags = noDoc (old.mesonFlags or []);
    });

    gst-plugins-good = gstPrev.gst-plugins-good.overrideAttrs (old: {
      mesonFlags = noDoc (old.mesonFlags or []);
    });
  });

  coreutils = noCheck prev.coreutils;
  gnutar = noCheck prev.gnutar;
  gnused = noCheck prev.gnused;
  gnugrep = noCheck prev.gnugrep;
  gawk = noCheck prev.gawk;
  findutils = noCheck prev.findutils;
  diffutils = noCheck prev.diffutils;
  gnupatch = noCheck prev.gnupatch;
  gzip = noCheck prev.gzip;
  bzip2 = noCheck prev.bzip2;
  xz = noCheck prev.xz;
  gnumake = noCheck prev.gnumake;
  file = noCheck prev.file;
  tzdata = noCheck prev.tzdata;
  rubberband = noCheck (prev.rubberband.override {enableJri = false;});

  jemalloc = noCheck prev.jemalloc;
  openapv = noCheck prev.openapv;
  glslang = noCheck prev.glslang;
  wget = noCheck prev.wget;
  handlr-regex = noCheck prev.handlr-regex;
  # Its code generators run on the bundled jimsh.
  sqlite = prev.sqlite.overrideAttrs (old:
    testsOff
    // {
      nativeBuildInputs = dropNamed ["tcl"] old.nativeBuildInputs;
      configureFlags = replaceFlags ["--with-tcl=" "--with-tclsh="] ["--disable-tcl"] old.configureFlags;
    });
  nh-unwrapped = prev.nh-unwrapped.overrideAttrs (testsOff // {nativeCheckInputs = [];});

  # Turn introspection (and the docs tied to it) off everywhere.
  gobject-introspection =
    prev.gobject-introspection
    // {
      meta = prev.gobject-introspection.meta // {platforms = [];};
    };

  intltool = prev.intltool.overrideAttrs (old: {
    nativeBuildInputs = swapXmlParser old.nativeBuildInputs;
    propagatedBuildInputs = swapXmlParser old.propagatedBuildInputs;
  });

  libpulseaudio = prev.libpulseaudio.overrideAttrs (old: {
    nativeBuildInputs = swapXmlParser old.nativeBuildInputs;
  });

  cmake = prev.cmake.override {isMinimalBuild = true;};

  # Skip flake8 on nixpkgs' own Python helper scripts.
  writers =
    prev.writers
    // {
      writePython3 = name: args: prev.writers.writePython3 name (args // {doCheck = false;});
      writePython3Bin = name: args: prev.writers.writePython3Bin name (args // {doCheck = false;});
    };

  # No Kerberos or scp:// for curl.
  curlMinimal = prev.curlMinimal.override {
    gssSupport = false;
    scpSupport = false;
  };

  # Only tc's xtables action uses iptables.
  iproute2 = prev.iproute2.overrideAttrs (old: {
    buildInputs = dropNamed ["iptables"] old.buildInputs;
  });

  # Only its tests need dejagnu.
  libffiReal = noCheck prev.libffiReal;

  audit = prev.audit.override {enablePython = false;};

  libcap_ng = prev.libcap_ng.overrideAttrs (old: {
    nativeBuildInputs = dropNamed ["swig"] old.nativeBuildInputs;
  });

  shadow = prev.shadow.overrideAttrs (old: {
    nativeBuildInputs = dropNamed ["itstool" "libxml2" "libxslt" "docbook-xsl-nons" "docbook-xml"] old.nativeBuildInputs;
    configureFlags = replaceFlags ["--enable-man"] ["--disable-man"] old.configureFlags;
    outputs = dropOutputs ["man"] old.outputs;
  });

  # Nothing in its build uses mold.
  microfetch = prev.microfetch.overrideAttrs (old: {
    nativeBuildInputs = dropNamed ["mold"] (old.nativeBuildInputs or []);
  });

  # Plain cargo instead of cargo-auditable.
  cargo-auditable-cargo-wrapper = final.cargo // {override = args: args.cargo or final.cargo;};

  kmodigest = prev.kmodigest.overrideAttrs (old:
    testsOff
    // {
      nativeBuildInputs = lib.filter (p: (p.name or "") != "cargo-nextest-hook.sh") old.nativeBuildInputs;
    });

  spandsp = prev.spandsp.overrideAttrs (old: {
    checkPhase =
      builtins.replaceStrings
      ["ademco_contactid_tests|dtmf_rx_tests"]
      ["ademco_contactid_tests|modem_echo_tests|dtmf_rx_tests"]
      old.checkPhase;
  });

  python313 = prev.python313.override {
    packageOverrides = pythonPackageOverrides;
  };

  python314 = prev.python314.override {
    packageOverrides = pythonPackageOverrides;
  };

  # ShellCheck is Haskell, so a full GHC build.
  writeShellApplication = args:
    prev.writeShellApplication (
      {
        checkPhase = ''
          runHook preCheck
          ${prev.stdenv.shellDryRun} "$target"
          runHook postCheck
        '';
      }
      // args
    );

  nnn = prev.nnn.override {
    gnused = final.busybox;
  };

  iwd =
    (prev.iwd.override {
      coreutils = final.busybox;
    }).overrideAttrs {
      # Only the test scripts use these.
      pythonPath = [];
    };

  # From: https://codeberg.org/Z4il/nixos-configuration/src/commit/77558af/default.nix#L76
  # With modifications to drop extras.
  openssl = (noCheck prev.openssl).overrideAttrs (old: {
    installTargets = ["install_sw" "install_ssldirs"];
    outputs = dropOutputs ["man" "doc"] old.outputs;
    # Same text nixpkgs generates, but resolve env via PATH instead of a store path.
    postPatch = ''
      patchShebangs Configure
      substituteInPlace config --replace '/usr/bin/env' 'env'
      substituteInPlace crypto/async/arch/async_posix.h \
        --replace '!defined(__ANDROID__) && !defined(__OpenBSD__)' \
                  '!defined(__ANDROID__) && !defined(__OpenBSD__) && 0'
    '';
    postInstall =
      builtins.replaceStrings
      ["rm -r $etc/etc/ssl/misc" "rmdir $etc/etc/ssl/{certs,private}"]
      ["rm -rf $etc/etc/ssl/misc" "rm -rf $etc/etc/ssl/certs $etc/etc/ssl/private"]
      old.postInstall;
  });

  openresolv = prev.openresolv.override {
    coreutils = final.busybox;
  };

  cups = englishOnly (prev.cups.override {
    coreutils = final.busybox;
  });

  perl = prev.perl.override {
    coreutils = final.busybox;
  };

  alsa-ucm-conf = prev.alsa-ucm-conf.override {
    coreutils = final.busybox;
  };

  alsa-ucm-conf-asahi = prev.alsa-ucm-conf-asahi.override {
    alsa-ucm-conf = final.alsa-ucm-conf;
  };

  alsa-lib = prev.alsa-lib.override {
    alsa-ucm-conf = final.alsa-ucm-conf;
  };

  git = prev.git.override {
    coreutils = final.busybox;
    curl = prev.curlMinimal;
    gnugrep = final.busybox;
    gnused = final.busybox;
    gawk = final.busybox;
  };

  gitMinimal =
    (final.git.override {
      withManual = false;
      osxkeychainSupport = false;
      pythonSupport = false;
      perlSupport = false;
      rustSupport = false;
      withpcre2 = false;
      curl =
        if prev.stdenv.hostPlatform.isFreeBSD
        then prev.curlMinimal
        else prev.curl;
    }).overrideAttrs
    (old: {
      doInstallCheck = false;

      # Musl builds set NO_GETTEXT, and NO_TCLTK skips git-gui's translations.
      nativeBuildInputs = dropNamed ["gettext"] old.nativeBuildInputs;
      makeFlags = old.makeFlags ++ ["NO_TCLTK=1"];

      # Without Tcl/Tk, gitk and git-gui are never installed.
      postInstall = lib.replaceStrings [''rm "$out/$prog"''] [''rm -f "$out/$prog"''] old.postInstall;
    });

  writeShellScript = name: text:
    prev.writeScript name ''
      #!${final.bashNonInteractive}/bin/bash
      ${text}
    '';

  udevCheckHook = prev.emptyDirectory;

  libpcap = prev.libpcap.override {
    withRdma = false;
  };

  libjpeg_turbo = prev.libjpeg_turbo.override {
    enableJpeg8 = true; # Potentially breaking. YOLO.
  };

  libnotify = prev.libnotify.override {
    withIntrospection = false;
  };

  dconf =
    (prev.dconf.override {
      withIntrospection = false;
      withDocs = false;
    }).overrideAttrs
    (old: {
      nativeBuildInputs = dropNamed ["gtk-doc"] old.nativeBuildInputs;
    });

  elfutils =
    (prev.elfutils.override {
      enableDebuginfod = false;
    }).overrideAttrs
    (old: {
      # Musl defines iovec, so take it from sys/uio.h.
      postPatch =
        (old.postPatch or "")
        + ''
          substituteInPlace backends/aarch64_initreg.c \
            --replace-fail '<linux/uio.h>' '<sys/uio.h>'
        '';
    });

  fontforge = prev.fontforge.override {
    withGTK = false;
    withPython = false;
    withExtras = false;
  };

  libdrm = prev.libdrm.override {
    withIntel = false;
    withValgrind = false;
  };

  libva = prev.libva.override {
    minimal = true;
  };

  libopenmpt = prev.libopenmpt.override {
    usePulseAudio = false;
  };

  libcanberra = mkCanberra prev.libcanberra;
  libcanberra-gtk3 = mkCanberra prev.libcanberra-gtk3;

  fftw = trimFftw prev.fftw;
  fftwSinglePrec = trimFftw prev.fftwSinglePrec;

  xdg-desktop-portal-gtk = prev.xdg-desktop-portal-gtk.overrideAttrs (old: {
    mesonFlags = (old.mesonFlags or []) ++ ["-Dwallpaper=disabled" "-Dlockdown=disabled"];
    buildInputs =
      dropNamed ["gnome-settings-daemon"] (dropPkgs [prev.gnome-desktop] (old.buildInputs or []))
      ++ [gsdSchemas];
  });

  lsp-plugins =
    (prev.lsp-plugins.override {
      buildVST3 = false;
      buildVST2 = false;
      buildCLAP = false;
      buildLV2 = true;
      buildLADSPA = false;
      buildJACK = false;
      buildGStreamer = false;
    }).overrideAttrs
    (old: {
      buildInputs = dropNamed [
        "jack2"
        "ladspa-header"
        "gstreamer"
        "gst-plugins-base"
        "libxrandr"
        "libglvnd"
        "glu"
      ] (old.buildInputs or []);

      configurePhase = ''
        runHook preConfigure

        make $makeFlags config \
          SUB_FEATURES="ui standalone launcher xdg jack pipewire gst clap ladspa vst2 vst3"

        runHook postConfigure
      '';

      # No dlmopen on musl.
      postPatch =
        (old.postPatch or "")
        + lib.optionalString prev.stdenv.hostPlatform.isMusl ''
          substituteInPlace modules/lsp-runtime-lib/src/main/ipc/Library.cpp \
            --replace-fail \
              "::dlmopen(LM_ID_NEWLM, str, RTLD_NOW)" \
              "::dlopen(str, RTLD_NOW)"
        '';
    });

  keyutils = let
    base = prev.keyutils.overrideAttrs (old: {
      outputs = dropOutputs ["man"] (old.outputs or []);
      postInstall = (old.postInstall or "") + ''rm -rf "$out/share/man"'';
    });
  in
    if isClang prev
    then addCflags "-Wno-error=unused-but-set-global" base
    else base;

  # The clang ffmpeg fix in toolchain.nix carries over through `prev.ffmpeg`.
  ffmpeg-headless =
    (prev.ffmpeg-headless.override {
      withV4l2 = false;
      withV4l2M2m = true;

      withVaapi = true;
      withVidStab = false;
      withOpencl = false;

      withRubberband = false;
      withSvtav1 = false;
      withX264 = false;
      withX265 = false;
      withXvid = false;
      withMp3lame = false;
      withAom = false;
      withOpenmpt = false;
      withSsh = false;
      withRist = false;
      withSrt = false;
      withDvdread = false;
      withDvdnav = false;
      withBluray = false;
      withZvbi = false;
      withAss = false;
      withZimg = false;
      withSpeex = false;
      withOpenapv = false;
      withOpenjpeg = false;
      withAmf = false;
      withCudaLLVM = false;
      withCuvid = false;
      withNvcodec = false;
      withNvdec = false;
      withNvenc = false;

      withDocumentation = false;
      withHtmlDoc = false;
      withManPages = false;
      withPodDoc = false;
      withTxtDoc = false;
      withDoc = false;
    }).overrideAttrs
    testsOff;

  linux-firmware = prev.linux-firmware.overrideAttrs (old: {
    # Only for USB Ethernet adapters.
    postInstall =
      (old.postInstall or "")
      + ''
        find $out/lib/firmware -mindepth 1 -maxdepth 1 ! -name rtl_nic -exec rm -rf {} +

        # Clean up dangling WHENCE symlinks.
        find -L $out/lib/firmware -type l -delete
      '';
  });
}
