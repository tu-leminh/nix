# Evidence for unexplained resets. Twice (2026-12-07, 2026-12-09) the box reset
# itself with the AMD reset reason "an uncorrected error caused a data fabric
# sync flood event"; a sync flood leaves nothing in the OS logs, so collect
# what can be collected around it:
# - rasdaemon records machine-check, PCIe AER and memory errors (corrected ones
#   too, which often come before a fatal one) in /var/lib/rasdaemon.
# - At boot, a notice on ntfy (topic `homelab`) when the previous boot didn't
#   shut down cleanly, with the firmware's reset reason, plus metrics for it.
# - Every 5 min, PCIe AER and rasdaemon counts as Prometheus metrics; argohome
#   alerts when they grow.
{ config, pkgs, ... }:
let
  textDir = "/var/lib/prometheus-node-exporter-text";

  bootCheck = pkgs.writeShellScript "boot-reset-check" ''
    export PATH=${pkgs.lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.curl config.systemd.package config.services.k3s.package ]}
    set -u
    line=$(journalctl -k -b 0 -o cat | grep -m1 'Previous system reset reason' || true)
    code=$(printf '%s' "$line" | sed -n 's/.*\[\(0x[0-9a-fA-F]*\)\].*/\1/p')
    reason=$(printf '%s' "''${line#*]: }" | tr -d '"\\')
    [ -n "$line" ] || reason=""
    # A clean shutdown or reboot ends the journal with these; a reset or
    # power loss just stops mid-stream.
    if journalctl -b -1 -o cat -n 400 --no-pager | grep -qE 'Journal stopped|Reached target.*(Shutdown|Power-Off|Reboot)'; then clean=1; else clean=0; fi
    last=$(journalctl -b -1 -o short-iso -n 1 --no-pager | tail -1 | cut -d' ' -f1)

    tmp=$(mktemp "${textDir}/.boot_reset.XXXXXX")
    {
      echo '# HELP homelab_boot_clean_shutdown Whether the previous boot shut down cleanly (1) or stopped abruptly (0).'
      echo '# TYPE homelab_boot_clean_shutdown gauge'
      echo "homelab_boot_clean_shutdown $clean"
      echo '# HELP homelab_boot_reset_reason_info Reset reason the firmware reported for this boot.'
      echo '# TYPE homelab_boot_reset_reason_info gauge'
      echo "homelab_boot_reset_reason_info{code=\"''${code:-none}\",reason=\"''${reason:-none}\"} 1"
    } > "$tmp"
    chmod 644 "$tmp"
    mv "$tmp" "${textDir}/boot_reset.prom"

    # Once per boot: a config switch that restarts this unit stays quiet.
    [ "$clean" = 1 ] || [ -e /run/boot-reset-notified ] && exit 0
    msg="Previous boot stopped at ''${last:-?} without shutting down. Reset reason: ''${reason:-none recorded (power loss?)}"
    # k3s and ntfy come up a few minutes after boot.
    kc() { k3s kubectl -n infra "$@"; }
    for _ in $(seq 40); do
      token=$(kc get secret ntfy-publisher -o jsonpath='{.data.token}' 2>/dev/null | base64 -d) || token=""
      host=$(kc get svc ntfy -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null) || host=""
      if [ -n "$token" ] && [ -n "$host" ] && curl -fsS -o /dev/null -H "Authorization: Bearer $token" \
        -H "Title: Unclean restart" -H "Priority: 4" -H "Tags: rotating_light" -d "$msg" "http://$host/homelab"; then
        touch /run/boot-reset-notified
        exit 0
      fi
      sleep 15
    done
    echo "could not post to ntfy: $msg" >&2
    exit 1
  '';

  errorMetrics = pkgs.writeShellScript "hardware-error-metrics" ''
    export PATH=${pkgs.lib.makeBinPath [ pkgs.coreutils pkgs.gawk pkgs.sqlite ]}
    set -eu
    tmp=$(mktemp "${textDir}/.hardware_errors.XXXXXX")
    {
      # Counted since boot by the kernel.
      echo '# HELP homelab_pcie_aer_errors_total PCIe AER errors reported by a device since boot.'
      echo '# TYPE homelab_pcie_aer_errors_total counter'
      for d in /sys/bus/pci/devices/*; do
        [ -r "$d/aer_dev_correctable" ] || continue
        for s in correctable nonfatal fatal; do
          v=$(awk '/^TOTAL_ERR_/ {print $2}' "$d/aer_dev_$s")
          echo "homelab_pcie_aer_errors_total{device=\"$(basename "$d")\",severity=\"$s\"} ''${v:-0}"
        done
      done
      # Kept across boots in rasdaemon's database, one table per event type.
      db=/var/lib/rasdaemon/ras-mc_event.db
      if [ -r "$db" ]; then
        echo '# HELP homelab_ras_events_total Hardware error events recorded by rasdaemon.'
        echo '# TYPE homelab_ras_events_total counter'
        for t in $(sqlite3 -readonly "$db" "select name from sqlite_master where type='table'"); do
          echo "homelab_ras_events_total{table=\"$t\"} $(sqlite3 -readonly "$db" "select count(*) from $t")"
        done
      fi
    } > "$tmp"
    chmod 644 "$tmp"
    mv "$tmp" "${textDir}/hardware_errors.prom"
  '';
in
{
  hardware.rasdaemon.enable = true;

  systemd.services.boot-reset-check = {
    description = "Report an unclean previous shutdown and the reset reason";
    wantedBy = [ "multi-user.target" ];
    after = [ "k3s.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      StateDirectory = "prometheus-node-exporter-text";
      ExecStart = bootCheck;
    };
  };

  systemd.services.hardware-error-metrics = {
    description = "Export PCIe AER and rasdaemon counts for node-exporter";
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "prometheus-node-exporter-text";
      ExecStart = errorMetrics;
    };
  };
  systemd.timers.hardware-error-metrics = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "5min";
    };
  };
}
