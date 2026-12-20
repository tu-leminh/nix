# Runtime storage config for the bcachefs pool: first-boot per-directory
# tiering and SMART monitoring. Split from ./storage.nix because these need
# `pkgs` and set NixOS-only options, which would break the standalone disko CLI
# run (`disko --mode disko .../storage.nix`). ./default.nix imports both.
{ config, pkgs, ... }:
let
  poolUuid = "27cac550-3836-765c-d107-51d27ab4a6e1";
  # Every pool member, by names that don't depend on the controller where
  # possible: wwn- and nvme- links stay the same on the motherboard ports and
  # on the HBA, unlike ata-. The KingDian has no WWN, so its ata- link is the
  # only option and would change if moved to another controller. Update this
  # list when a device is added to or removed from the pool.
  poolMembers = map (p: "/dev/disk/by-id/${p}") [
    "nvme-CT2000P3PSSD8_2350E88850A3-part3" # nvme0 (pool.ssd.nvme0)
    "nvme-SAMSUNG_MZVPW128HEGM-00000_S347NY0HB00581-part1" # nvme1 (pool.ssd.nvme1)
    "wwn-0x5001b444a7644f5c-part1" # ssd0 WD Blue (pool.ssd.ssd0)
    "ata-KingDian_S280_120GB_2019091100618-part1" # ssd1 KingDian 120G (pool.ssd.ssd1)
    "wwn-0x5000cca8c8d1e9ba-part1" # hdd0 HGST (pool.hdd.hdd0)
    "wwn-0x50014ee6aff0da44-part1" # hdd1 WD (pool.hdd.hdd1)
    "wwn-0x5000cca2567beb8c-part1" # hdd2 HGST 10T SAS, on the HBA (pool.hdd.hdd2)
  ];

  # Hot-plug notice: a disk added or removed after boot is posted to the
  # self-hosted ntfy (topic `homelab`, argohome apps/infra/ntfy) with its model,
  # serial, size and whether it belongs to the pool, and smartd rescans so a
  # new disk gets its scheduled self-tests. Never adds anything to the pool.
  diskHotplug = pkgs.writeShellScript "disk-hotplug" ''
    export PATH=${pkgs.lib.makeBinPath [ pkgs.coreutils pkgs.util-linux pkgs.smartmontools pkgs.curl pkgs.gnused config.services.k3s.package config.systemd.package ]}
    action=$1 dev=$2 serial=''${3:-?} model=''${4:-?}
    # udev replays "add" for every disk while booting; only later events are news.
    [ "$(cut -d. -f1 /proc/uptime)" -ge 300 ] || exit 0
    systemctl kill -s HUP smartd.service || true
    if [ "$action" = add ]; then
      sleep 5 # partitions and their udev links
      # A disk the mounted pool already uses can't have just been plugged in:
      # this is a replayed event (`udevadm trigger`), not news.
      for b in /sys/fs/bcachefs/${poolUuid}/dev-*/block; do
        case "$(basename "$(readlink -f "$b")")" in "$dev"*) exit 0 ;; esac
      done
      size=$(lsblk -dno SIZE "/dev/$dev" | tr -d ' ')
      tran=$(lsblk -dno TRAN "/dev/$dev")
      # blkid is only reliable on a disk the pool isn't writing to, as here.
      if blkid -p -o value -s UUID "/dev/$dev"* 2>/dev/null | grep -qx ${poolUuid}; then pool="pool member, not attached"; else pool="not in the pool"; fi
      health=$(smartctl -H "/dev/$dev" | sed -n 's/.*\(test result\|Health Status\): *//p')
      title="Disk added"
      msg="$model ($size, $tran), serial $serial: $pool, SMART ''${health:-unknown}"
    else
      title="Disk removed"
      msg="$model, serial $serial"
    fi
    kc() { k3s kubectl -n infra "$@"; }
    token=$(kc get secret ntfy-publisher -o jsonpath='{.data.token}' | base64 -d)
    host=$(kc get svc ntfy -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
    curl -fsS -o /dev/null -H "Authorization: Bearer $token" -H "Title: $title" \
      -H "Tags: floppy_disk" -d "$msg" "http://$host/homelab"
  '';
in
{
  # The LSI SAS3008 HBA's driver. The root is the pool, mounted from the
  # initrd, which only has the default modules (ahci, nvme, ...): without
  # this, pool members on the HBA are invisible at mount time and boot fails.
  boot.initrd.availableKernelModules = [ "mpt3sas" ];

  # The root mount is by the pool's UUID, which resolves as soon as any one
  # member appears (the NVMe ones come up first), and degraded=very then
  # mounts without the rest. Hold the mount until every member is present, up
  # to 30s: a disk that is really gone still boots degraded after the wait.
  boot.initrd.systemd.services.wait-pool-members = {
    description = "Wait for every bcachefs pool member";
    wantedBy = [ "sysroot.mount" ];
    before = [ "sysroot.mount" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig.Type = "oneshot";
    script = ''
      for i in $(seq 30); do
        missing=""
        for d in ${toString poolMembers}; do [ -e "$d" ] || missing="$missing $d"; done
        [ -z "$missing" ] && exit 0
        sleep 1
      done
      echo "pool members still missing after 30s:$missing; mounting degraded" >&2
    '';
  };

  # SATA HDDs (the 2.5" laptop ones, hdd0/hdd1) ship with APM 128, which parks
  # the heads after a few seconds idle: thousands of load cycles a day under the
  # pool's I/O, hdd0 already far past its rating. APM 254 keeps the heads
  # loaded; it resets on power-up, so set it whenever the disk appears.
  #
  # Every HDD gets the BFQ scheduler and a queue depth of 32 (decision 0009).
  # With mq-deadline a bulk reader or writer starved video playback on the
  # same disk (6.7 MB/s against a needed 10); BFQ shares the disk per process
  # and kept 10. The SAS drive defaults to 254 queued commands, which lets its
  # firmware reorder for throughput past any scheduler; the SATA ones are
  # already at 32. Depth 8 was worse.
  boot.kernelModules = [ "bfq" ];
  services.udev.extraRules = ''
    ACTION=="add|remove", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", KERNEL=="sd*|nvme*n*", RUN+="${config.systemd.package}/bin/systemd-run --no-block --collect --quiet ${diskHotplug} $env{ACTION} $kernel $env{ID_SERIAL_SHORT} $env{ID_MODEL}"
    ACTION=="add", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", KERNEL=="sd*", ENV{ID_BUS}=="ata", ATTR{queue/rotational}=="1", RUN+="${pkgs.hdparm}/bin/hdparm -B 254 /dev/%k"
    ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", KERNEL=="sd*", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}="bfq", ATTR{device/queue_depth}="32"
  '';

  # Pool default is replicas=2 with erasure coding on (set below; the format
  # args in ./storage.nix can't change an existing pool), metadata on the SSDs.
  # Tiering: writes land on the SSDs, data moves to the HDDs in the
  # background, and reads promote a cached copy back to the SSDs.
  # Per-directory exceptions: tier1 keeps 3 replicas (3+2 with EC), /var is
  # pinned to the SSDs, and tier3 is 1 replica, no EC, written to the HDDs (no
  # SSD write or read cache): torrents, media and metrics were most of the
  # ~160 GB/day written to the 2T Crucial, which also holds /boot. tier3's
  # background target is `pool`, every device: what spills onto the SSDs when
  # the HDDs are full stays there instead of being moved back and forth
  # (decision 0008). `none` can't do that: bcachefs falls back to the
  # foreground target. So every label sits under `pool.` (pool.ssd.nvme0,
  # pool.hdd.hdd0, ...). bcachefs inherits these to newly written files and
  # reconciles existing ones in the background. The stamp is versioned: bump it
  # to re-run this after changing the options below (v12 = v11 with labels
  # under `pool.` and tier3's background target `pool`).
  systemd.services.bcachefs-tiering = {
    description = "Per-directory bcachefs redundancy";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    unitConfig.ConditionPathExists = "!/var/lib/bcachefs-tiering-v12.done";
    path = [
      pkgs.bcachefs-tools
      pkgs.util-linux
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      set -eu
      # Persisted in the superblock; any member device works as the handle.
      h=/dev/disk/by-id/wwn-0x5001b444a7644f5c-part1
      # Move pre-v12 labels (ssd.*, hdd.*) under pool. Targets naming the old
      # groups find no devices until the options below are set, seconds later.
      for d in /sys/fs/bcachefs/${poolUuid}/dev-*; do
        label=$(cat "$d/label")
        case $label in
          ssd.* | hdd.*) bcachefs set-fs-option --label="pool.$label" -d "''${d##*-}" "$h" ;;
        esac
      done
      bcachefs set-fs-option --erasure_code=1 --metadata_target=pool.ssd \
        --foreground_target=pool.ssd --background_target=pool.hdd \
        --promote_target=pool.ssd "$h"
      bcachefs set-file-option --remove-all --data_replicas=3 /data/tier1
      bcachefs set-file-option --remove-all --data_replicas=1 --erasure_code=0 \
        --foreground_target=pool.hdd --background_target=pool --promote_target=none /data/tier3

      # Clear the overrides earlier layouts left (SSD pins, read cache, manual
      # ones). --remove-all re-inherits down the tree but stops at children
      # with their own options, so each one is named.
      bcachefs set-file-option --remove-all /var/lib/rancher /var/lib/kubelet \
        /data/tier2 /data/tier2/configs /data/tier3/monitoring

      # /var (~40G: k3s's SQLite datastore, containerd, logs) on the SSDs:
      # on the HDDs the datastore's commits stall and k3s exits (#4, and
      # again on 2026-11-24 during a mass delete). EC is off because a stripe
      # limited to the SSDs can't form (two SSDs at 2M, two at 1M), so
      # reconcile would park it as pending forever.
      bcachefs set-file-option --remove-all --data_replicas=2 --erasure_code=0 \
        --foreground_target=pool.ssd --background_target=pool.ssd /var
      # /nix/store is a read-only bind mount, where set-file-option fails per
      # file yet exits 0; remount it rw in a private namespace, as nix-daemon does.
      unshare -m ${pkgs.runtimeShell} -euc '
        mount -o remount,bind,rw /nix/store
        bcachefs set-file-option --remove-all /nix /nix/store
      '
      touch /var/lib/bcachefs-tiering-v12.done
    '';
  };

  # SMART monitoring for the physical disks. Covers physical device health
  # only (reallocated/pending sectors, temperature) — it knows nothing about
  # the bcachefs layer itself (replica degradation, checksum errors, scrub
  # status). Check `bcachefs fs usage -h /` periodically for that.
  # Self-tests: one short test a week per disk (Sunday 02:00), no long tests:
  # a long test runs for hours to a day on the big HDDs and slows the pool,
  # and the health attributes are watched continuously anyway. DEVICESCAN
  # covers every disk present, including ones plugged in later (smartd
  # rescans on hot-plug, see diskHotplug).
  services.smartd = {
    enable = true;
    autodetect = true;
    defaults.autodetected = "-a -s S/../../7/02";
  };
  environment.systemPackages = [ pkgs.smartmontools ];

  # Self-test results as Prometheus metrics (./smart-selftest.jq), for
  # node-exporter's textfile collector; smartctl_exporter doesn't read the
  # self-test log. Shown per disk on Homepage (argohome).
  systemd.services.smart-selftest-metrics = {
    description = "Export SMART self-test results for node-exporter";
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "prometheus-node-exporter-text";
    };
    path = [ pkgs.smartmontools pkgs.jq pkgs.gawk ];
    script = ''
      set -eu
      dir=/var/lib/prometheus-node-exporter-text
      tmp=$(mktemp "$dir/.smart_selftest.XXXXXX")
      # smartctl's exit status is a bitmask of disk conditions, not failure.
      for dev in $(smartctl --scan | awk '{print $1}'); do
        smartctl -j -a -l devstat -n standby "$dev" || true
      done | jq -rs -f ${./smart-selftest.jq} > "$tmp"
      chmod 644 "$tmp"
      mv "$tmp" "$dir/smart_selftest.prom"
    '';
  };
  systemd.timers.smart-selftest-metrics = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "10min";
    };
  };
}
