# Quiet fans that speed up only near the limits that matter. Temperature
# points, from datasheets and field studies:
# - HDDs: rated to 60 °C. Google's fleet study (FAST '07) saw failures rise
#   from about 40-45 °C on drives 3+ years old, and every HDD here is older.
#   So minimum speed to 40 °C, a gentle ramp to 45, steep to full at 50.
# - CPU (Ryzen 5 PRO 8605GE): AMD's limit is 95 °C and it boosts up to it by
#   design. Minimum to 70 °C, full at 90.
# All three fans bottom out at about 450 RPM from PWM 50 of 255 down (measured
# 2026-12-19), so 50 is the floor.
#
# fan2, the CPU fan, keeps the fan chip's own curve (SmartFan IV, pwm_enable
# 5) on the CPU temperature, so it works even if Linux hangs; cpu-fan-curve
# only rewrites its points, which the BIOS resets at every boot.
# fan4 and fan5, the HDD fans, need the HDDs' temperatures, which the chip
# can't read: hdd-fans sets them every 30 s from the hottest pool HDD. A drive
# in standby is skipped; one that can't be read means full speed. When
# hdd-fans stops for any reason, both go back to the BIOS curve. If the whole
# box hangs, the last speed set stays until the next boot.
{ pkgs, ... }:
let
  # Same disks as storage.nix's hdd0..2.
  hdds = [
    "/dev/disk/by-id/ata-HGST_HTS721010A9E630_JR1000D318DL7E"
    "/dev/disk/by-id/wwn-0x50014ee6aff0da44"
    "/dev/disk/by-id/wwn-0x5000cca2567beb8c"
  ];
  hddHeaders = [ 4 5 ];
  # °C:PWM points, linear in between; below the first and above the last the
  # end values hold.
  hddCurve = [ "40:50" "45:110" "50:255" ];
  # A falling temperature has to drop this much further before the fans slow.
  hysteresisC = 2;
  # fan2's five SmartFan IV points, °C:PWM.
  cpuCurve = [ "40:50" "70:50" "80:115" "85:180" "90:255" ];

  path = pkgs.lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep pkgs.jq pkgs.smartmontools ];
  chip = ''
    chip() {
      local f
      f=$(grep -lx 'nct679[0-9]' /sys/class/hwmon/hwmon*/name | head -1)
      [ -n "$f" ] && dirname "$f"
    }
  '';

  hddFans = pkgs.writeShellScript "hdd-fans" ''
    export PATH=${path}
    set -u
    ${chip}
    curve() {
      local t=$1 lt=0 lp=0 pt pp
      for p in ${toString hddCurve}; do
        pt=''${p%:*} pp=''${p#*:}
        if [ "$t" -le "$pt" ]; then
          if [ "$lt" = 0 ]; then echo "$pp"; else echo $(( lp + (pp - lp) * (t - lt) / (pt - lt) )); fi
          return
        fi
        lt=$pt lp=$pp
      done
      echo "$lp"
    }

    case "''${1:-}" in
      # Hand the HDD fans back to the BIOS curve.
      restore)
        h=$(chip) || exit 0
        for n in ${toString hddHeaders}; do echo 5 > "$h/pwm''${n}_enable"; done
        exit 0 ;;
      # hdd-fans curve 39 42 47: the PWM for each temperature, for testing.
      curve)
        shift; for t in "$@"; do echo "$t °C -> $(curve "$t")"; done
        exit 0 ;;
    esac

    cur=0
    while :; do
      hot=0 fail=0
      for d in ${toString hdds}; do
        # Exit 7: the drive is asleep (cool), and smartctl didn't wake it.
        j=$(smartctl -n standby,7 -j -A "$d") && rc=0 || rc=$?
        [ "$rc" = 7 ] && continue
        t=$(jq -r '.temperature.current // empty' <<<"$j" 2>/dev/null)
        if [ -z "$t" ]; then fail=1; elif [ "$t" -gt "$hot" ]; then hot=$t; fi
      done
      if [ "$fail" = 1 ]; then
        echo "a pool HDD's temperature couldn't be read: full speed" >&2
        cur=255
      else
        up=$(curve "$hot") down=$(curve $(( hot + ${toString hysteresisC} )))
        if [ "$up" -gt "$cur" ]; then cur=$up; elif [ "$down" -lt "$cur" ]; then cur=$down; fi
      fi
      h=$(chip) || { echo "no nct679x sensor chip" >&2; exit 1; }
      for n in ${toString hddHeaders}; do
        echo 1 > "$h/pwm''${n}_enable"
        echo "$cur" > "$h/pwm$n"
      done
      sleep 30
    done
  '';

  cpuFanCurve = pkgs.writeShellScript "cpu-fan-curve" ''
    export PATH=${path}
    set -eu
    ${chip}
    h=$(chip)
    i=1
    for p in ${toString cpuCurve}; do
      echo "''${p%:*}000" > "$h/pwm2_auto_point''${i}_temp"
      echo "''${p#*:}" > "$h/pwm2_auto_point''${i}_pwm"
      i=$(( i + 1 ))
    done
    echo 5 > "$h/pwm2_enable"
  '';
in
{
  boot.kernelModules = [ "nct6775" ];

  systemd.services.hdd-fans = {
    description = "Drive the HDD fans (headers 4 and 5) from the hottest HDD";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    serviceConfig = {
      ExecStart = hddFans;
      ExecStopPost = "${hddFans} restore";
      Restart = "always";
      RestartSec = 10;
    };
  };

  systemd.services.cpu-fan-curve = {
    description = "Quieter CPU fan curve (header 2) in the fan chip";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = cpuFanCurve;
    };
  };
}
