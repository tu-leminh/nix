# Quiet fans: the CPU fan (header 2) and the HDD fans (headers 4 and 5) all
# run the fan chip's own curve (SmartFan IV) on the CPU temperature, so no
# software is involved once it's set and they keep working if Linux hangs.
# fan-curves writes the points at boot, because the BIOS resets them.
#
# Points: AMD's limit for the Ryzen 5 PRO 8605GE is 95 °C. Measured
# 2026-12-19: it idles at 59-64 °C, and under full load settled at 81-82 °C
# with the fans at PWM ~145 on a later ramp, slowly. So minimum to 65 °C
# (silent at idle), then ramp early and reach full at 87. All three fans
# bottom out at about 450 RPM from PWM 50 of 255 down, so 50 is the floor.
# The HDDs (rated 60 °C) aren't measured by the chip; argohome alerts above
# 55 °C (SmartTemperatureHigh).
{ pkgs, ... }:
let
  headers = [ 2 4 5 ];
  # The chip's temperature source for the CPU (SMBUSMASTER 0, AMD SB-TSI).
  cpuSource = 7;
  # Five °C:PWM points.
  curve = [ "40:50" "65:50" "72:110" "80:180" "87:255" ];

  fanCurves = pkgs.writeShellScript "fan-curves" ''
    export PATH=${pkgs.lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep ]}
    set -eu
    h=$(dirname "$(grep -lx 'nct679[0-9]' /sys/class/hwmon/hwmon*/name | head -1)")
    for n in ${toString headers}; do
      echo ${toString cpuSource} > "$h/pwm''${n}_temp_sel"
      i=1
      for p in ${toString curve}; do
        echo "''${p%:*}000" > "$h/pwm''${n}_auto_point''${i}_temp"
        echo "''${p#*:}" > "$h/pwm''${n}_auto_point''${i}_pwm"
        i=$(( i + 1 ))
      done
      echo 5 > "$h/pwm''${n}_enable"
    done
  '';
in
{
  boot.kernelModules = [ "nct6775" ];

  systemd.services.fan-curves = {
    description = "Quiet fan curves on the CPU temperature, in the fan chip";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = fanCurves;
    };
  };
}
