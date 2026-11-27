{
  lib,
  stdenv,
  writeText,
  kernelRelease,
  kernelVersion,
}:

let
  identity = writeText "nixrhel-uname-identity.h" ''
    #define KERNEL_RELEASE ${builtins.toJSON kernelRelease}
    #define KERNEL_VERSION ${builtins.toJSON kernelVersion}
  '';
in
stdenv.mkDerivation {
  pname = "nixrhel-uname";
  version = "1";
  dontUnpack = true;
  buildPhase = ''
    runHook preBuild
    cp ${identity} identity.h
    $CC -std=c99 -Wall -Wextra -Werror -Os -static -I. ${./uname.c} -o uname
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm755 uname "$out/bin/uname"
    runHook postInstall
  '';
  meta = {
    description = "Static uname that prints a configured RHEL kernel identity";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "uname";
  };
}
