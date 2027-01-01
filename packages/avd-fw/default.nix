{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  meson,
  ninja,
  llvmPackages,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "avd-fw";
  version = "0.2.1";

  src = fetchFromGitHub {
    owner = "AsahiLinux";
    repo = "avd-fw";
    # Tag v${finalAttrs.version}.
    rev = "5fad25b3108017abe77fcc40ece5176bc3c4ed91";
    hash = "sha256-bd+v0IrOI0QT88G1M+8ySfidihRpyF62CeLfiirCYKg=";
  };

  nativeBuildInputs = [
    meson
    ninja
    llvmPackages.clang-unwrapped
    llvmPackages.lld
    llvmPackages.llvm
  ];

  # version.sh wants a git checkout.
  postPatch = ''
    substituteInPlace meson.build \
      --replace-fail "run_command('version.sh', 'get-vcs', check: true).stdout().strip()" \
                     "'v${finalAttrs.version}'"
    # No plain ld here.
    sed -i "/^c = /a c_ld = 'lld'" llvm.ini
  '';

  mesonFlags = [
    "--cross-file=llvm.ini"
    "-Dfirmwaredir=firmware"
    # The default, all_free, leaves out H.264 and H.265.
    "-Dvideo-codecs=all"
  ];

  hardeningDisable = ["all"];

  meta = {
    description = "Firmware for hardware decoding on Apple Silicon";
    homepage = "https://github.com/AsahiLinux/avd-fw";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
})
