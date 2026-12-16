
# hand to the disko CLI during install:
#   disko --mode disko /tmp/nix/hosts/homelab/nixos/storage.nix
# It is deliberately free of `pkgs` and other NixOS options so disko can
# evaluate it standalone — the runtime storage config that *does* need `pkgs`
# (per-directory tiering, SMART) lives in ./storage-services.nix, and both are
# pulled into the host by nixos-install via ./default.nix.
#
# Only metadata_target=pool.ssd is a format arg; the SSD/HDD tiering targets, EC
# and the per-directory exceptions are set at runtime in
# ./storage-services.nix (docs/decisions/0001). ESP (/boot) on the NVMe. Pool
# default replicas=2.
#
# A bare attrset, not a `{ ... }:` module function: the disko CLI does
# `import <file>` and only applies arguments if the result is a function, so a
# plain attrset can never trip a "called without required argument 'pkgs'"
# error. NixOS `imports` accepts a config-only attrset like this too.
let
  # Whole-disk bcachefs pool member on `dev`, tagged `label`.
  poolMember = dev: label: {
    type = "disk";
    device = dev;
    content = {
      type = "gpt";
      partitions.pool = {
        size = "100%";
        content = { type = "bcachefs"; filesystem = "pool"; inherit label; };
      };
    };
  };

  # Mount even with a member missing and its data lost: tier3 keeps one copy
  # spread over every device, so losing any disk loses some of it, and the
  # default (degraded=ask) then refuses the boot outright. Booting lets the
  # dead disk be removed with `bcachefs device remove --force`; the
  # BcachefsDataDegraded alert reports the state.
  subvolume = mountpoint: {
    inherit mountpoint;
    mountOptions = [ "degraded=very" ];
  };
in
{
  disko.devices = {
    disk = {
      # NVMe: ESP (/boot) + pool member.
      nvme = {
        type = "disk";
        device = "/dev/disk/by-id/nvme-CT2000P3PSSD8_2350E88850A3";
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              priority = 1;
              size = "1G";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            # Raw disk swap, layered under zram (see ./swap.nix) as overflow
            # capacity rather than a replacement for it. Explicit priority:
            # disko falls back to alphabetical partition order ("pool" before
            # "swap"), and pool's size="100%" would otherwise claim all
            # remaining space before this partition gets created.
            swap = {
              priority = 2;
              size = "32G";
              content = {
                type = "swap";
                priority = 10; # lower than zram's, so zram is exhausted first
              };
            };
            pool = {
              priority = 3;
              size = "100%";
              content = { type = "bcachefs"; filesystem = "pool"; label = "pool.ssd.nvme0"; };
            };
          };
        };
      };

      ssd = poolMember "/dev/disk/by-id/wwn-0x5001b444a7644f5c" /* WD Blue WDS500G2B0A */ "pool.ssd.ssd0";
      # Added online 2026-12-16 via `bcachefs device add --label=pool.ssd.ssd1`;
      # recorded here so a disko reinstall reproduces the live layout. mSATA
      # with no WWN, so the ata- by-id is the only one available.
      ssd1 = poolMember "/dev/disk/by-id/ata-KingDian_S280_120GB_2019091100618" /* KingDian S280 120GB (mSATA) */ "pool.ssd.ssd1";
      # Added online post-install via `bcachefs device add --label=pool.ssd.nvme1`;
      # recorded here so a disko reinstall reproduces the live layout.
      nvme1 = poolMember "/dev/disk/by-id/nvme-SAMSUNG_MZVPW128HEGM-00000_S347NY0HB00581" "pool.ssd.nvme1";
      hdd0 = poolMember "/dev/disk/by-id/wwn-0x5000cca8c8d1e9ba" /* HGST HTS721010A9E630 */ "pool.hdd.hdd0";
      hdd1 = poolMember "/dev/disk/by-id/wwn-0x50014ee6aff0da44" /* WD WD5000LPVX */ "pool.hdd.hdd1";
      # hdd2 was a Seagate ST2000LM007 (2T) until it died on 2026-11-24
      # (removed with `bcachefs device remove --force`); the label now belongs
      # to this used 10T SAS drive on the HBA, added online with
      # `bcachefs device add --label=pool.hdd.hdd2` after a full badblocks pass.
      hdd2 = poolMember "/dev/disk/by-id/wwn-0x5000cca2567beb8c" /* HGST HUH721010AL4200 (SAS) */ "pool.hdd.hdd2";
    };

    bcachefs_filesystems.pool = {
      type = "bcachefs_filesystem";
      # Never add --casefold: it breaks overlayfs
      extraFormatArgs = [
        "--metadata_target=pool.ssd"
        "--replicas=2"
        # kernel-minimum copygc reserve (valid range 5-21, default 8); 8% holds
        # back ~490G on this pool. Runtime-tunable via `bcachefs set-fs-option`
        # if the fuller reserve is ever needed again.
        "--gc_reserve_percent=5"
      ];
      subvolumes = {
        "root" = subvolume "/";
        "data/tier1" = subvolume "/data/tier1";
        "data/tier2" = subvolume "/data/tier2";
        "data/tier3" = subvolume "/data/tier3";
      };
    };
  };
}
