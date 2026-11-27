{ pkgs }:

let
  fetchRockyRpm =
    {
      repository,
      subdir,
      rpm,
      hash,
    }:
    pkgs.fetchurl {
      url = "https://dl.rockylinux.org/vault/rocky/8.8/${repository}/x86_64/os/Packages/${subdir}/${rpm}";
      inherit hash;
    };

  unpackRpms =
    name: rpms:
    pkgs.runCommand name
      {
        nativeBuildInputs = [
          pkgs.cpio
          pkgs.rpm
        ];
      }
      ''
        mkdir -p "$out"
        cd "$out"
        for rpm in ${pkgs.lib.escapeShellArgs rpms}; do
          rpm2cpio "$rpm" | cpio -idm --quiet
        done
      '';

  # Unmodified upstream Rocky Linux 8.8 x86_64 binary RPMs (never patchelfed).
  x64Fixture = unpackRpms "rhel8-x86_64-binary-fixture" [
    (fetchRockyRpm {
      repository = "BaseOS";
      subdir = "s";
      rpm = "sqlite-3.26.0-18.el8_8.x86_64.rpm";
      hash = "sha256-TRj9NIrS90g3tKN0lEvoZ7/OxQMnEqH24ZvEUsARtcU=";
    })
    (fetchRockyRpm {
      repository = "AppStream";
      subdir = "z";
      rpm = "zstd-1.4.4-1.el8.x86_64.rpm";
      hash = "sha256-OlvqPyn5K9G0hl8SmsiAeiAgHM+32Ae45uWnp3F0oqw=";
    })
    (fetchRockyRpm {
      repository = "BaseOS";
      subdir = "x";
      rpm = "xz-5.2.4-4.el8_6.x86_64.rpm";
      hash = "sha256-2dMTaVY+vrR3/g1m69I6/uBpnePnXjb7gYYnYCvArsQ=";
    })
    (fetchRockyRpm {
      repository = "AppStream";
      subdir = "s";
      rpm = "socat-1.7.4.1-1.el8.x86_64.rpm";
      hash = "sha256-EmU5ONlBr6+6p/7dV2/qWtmmkSS1ADrvGWuLXSYVR0c=";
    })
    (fetchRockyRpm {
      repository = "AppStream";
      subdir = "g";
      rpm = "gcc-toolset-9-dwz-0.12-1.1.el8.x86_64.rpm";
      hash = "sha256-X4Jhpx9is/tOFHJxi4GxGJZS5ycQ03326zgpa1tUP0s=";
    })
    (fetchRockyRpm {
      repository = "AppStream";
      subdir = "g";
      rpm = "glx-utils-8.4.0-5.20181118git1830dcb.el8.x86_64.rpm";
      hash = "sha256-dRBWo8qfNx3jmeKPAmk0e4uDJTQBys6VpUIMMHFPvbI=";
    })
    (fetchRockyRpm {
      repository = "AppStream";
      subdir = "x";
      rpm = "xorg-x11-utils-7.5-28.el8.x86_64.rpm";
      hash = "sha256-t4uYQYISrhbvCPEj+zkCNSzHIxSRlFA5wuFE3QP8fwQ=";
    })
  ];

  # Unmodified x86_64 application + private shared library mounted under /opt.
  optJqFixture = unpackRpms "rhel8-opt-jq-fixture" [
    (fetchRockyRpm {
      repository = "AppStream";
      subdir = "j";
      rpm = "jq-1.6-6.el8.x86_64.rpm";
      hash = "sha256-13AO6r4lUivXVW6AiqxwB+l6qVo7FhFOtcfR9cKrYEc=";
    })
  ];

  # Unmodified upstream Rocky Linux 8.8 i686 (32-bit) binary RPMs.
  i686Fixture = unpackRpms "rhel8-i686-binary-fixture" [
    (fetchRockyRpm {
      repository = "PowerTools";
      subdir = "c";
      rpm = "cppunit-1.14.0-4.el8.i686.rpm";
      hash = "sha256-Zjy1uWgwMDijPpJFgvaOlhFt40ULrl9mfEdkWJisSys=";
    })
    (fetchRockyRpm {
      repository = "BaseOS";
      subdir = "g";
      rpm = "glibc-2.28-225.el8_8.6.i686.rpm";
      hash = "sha256-pTDVyqP16lzuCXknFCTPQaOyvoUlTqH1RKce7apK0O4=";
    })
  ];

  appEnv = pkgs.rhel8.mkEnv {
    name = "nixrhel-app-env";
    xvfb = true;
    xvfbArgs = "-screen 0 800x600x24";
    environment.LD_LIBRARY_PATH = "/opt/rhel8-jq/usr/lib64";
    mounts = [
      {
        source = optJqFixture;
        target = "/opt/rhel8-jq";
        readOnly = true;
      }
    ];
  };
in
pkgs.runCommand "nixrhel-runtime-check"
  {
    nativeBuildInputs = [
      pkgs.binutils
      pkgs.nixrhel
      appEnv
      pkgs.shellcheck
    ];
    env = {
      RHEL_X64_FIXTURE = x64Fixture;
      RHEL_I686_FIXTURE = i686Fixture;
      RHEL_OPT_JQ = optJqFixture;
    };
  }
  ''
    shellcheck ${./runtime-check.sh}
    bash ${./runtime-check.sh}
  ''
