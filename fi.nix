let
  sources = import ./.tack;

  mkHost = {
    system,
    modules,
    # Finix, or a fork of it such as harmonix. Modules get it as the `base` argument.
    base ? sources.finix,
    overlays ? [],
    stdenv ? null,
    libc ? null,
  }: let
    pkgs = import sources.nixpkgs {
      inherit overlays;
      localSystem =
        if libc == null
        then {inherit system;}
        else {
          inherit system;
          config = libc;
        };
      config =
        {allowUnfree = true;}
        // (
          if stdenv == null
          then {}
          else {replaceStdenv = stdenv;}
        );
    };
  in
    base.lib.harmonixSystem {
      inherit (pkgs) lib;
      specialArgs = {
        inherit sources;
        inherit base;
        modulesPath = toString sources.nixpkgs + "/nixos/modules";
      };
      modules = [{nixpkgs.pkgs = pkgs.lib.mkDefault pkgs;}] ++ modules;
    };
in {
  finixConfigurations = {
    necomac = mkHost {
      base = sources.harmonix;
      system = "aarch64-linux";
      libc = "aarch64-unknown-linux-musl";
      stdenv = import ./hosts/necomac/stdenv.nix {cpu = "apple-m1";};
      overlays = map import [
        ./hosts/necomac/apple-silicon-support/packages/overlay.nix
        ./hosts/necomac/overlays/toolchain.nix
        ./hosts/necomac/overlays/trim.nix
        ./hosts/necomac/overlays/apps.nix
      ];

      modules = with sources.harmonix.nixosModules; [
        ./hosts/necomac/configuration.nix
        s6-rc
        s6-log
        finit
        mdevd
        seatd
        nix-daemon
        brightnessctl
        openssh
        sysklogd
        limine
        polkit
        getty
        bash
        dhcpcd
        iwd
        tuigreet
        rtkit
        pipewire
        wireplumber
        bluetooth
        doas
        anacron
        mango
        zzz
      ];
    };

    necoarc = mkHost {
      system = "x86_64-linux";
      modules = with sources.finix.nixosModules;
        [
          ./hosts/necoarc/configuration.nix
          nix-daemon
          nano
          chronyd
          brightnessctl
          openssh
          openbox
          sysklogd
          limine
          sudo
          polkit
          rtkit
          getty
          bash
          dhcpcd
          iwd
          gvfs
          ly
          gnome-keyring
          xwayland-satellite
          power-profiles-daemon
          pipewire
          wireplumber
          bluetooth
          docker
        ]
        ++ (with sources.finix-community.nixosModules; [
          steam
        ]);
    };
  };
}
