# Prometheus textfile metrics for SMART self-tests, plus the per-disk wear and
# spin counters Homepage shows, from an array of `smartctl -j -a -l devstat`
# outputs (one per disk). Read by node-exporter's textfile collector (argohome
# apps/infra/monitoring). Everything is labelled by serial: device names
# change between boots, which would break increase() over a reboot.
#
# Status codes, per smartmontools ataprint.cpp / nvmeprint.cpp:
#   ATA  status byte, high nibble: 0 ok, 1-2 aborted, 3-8 failed, 0xf running
#   NVMe result: 0 ok, 5-7 failed, everything else aborted
#   SCSI (SAS) result: 0 ok, 1-2 aborted, 3-7 failed, 15 running; codes
#        1/5 short, 2/6 long (background/foreground), per scsiprint.cpp
# All logs are newest first.

def esc: tostring | gsub("\\\\"; "\\\\") | gsub("\""; "\\\"") | gsub("\n"; " ");

def kind($code): ($code % 128) as $c
  | if $c == 1 then "short" elif $c == 2 then "long" else "other" end;
def skind($code): if $code == 1 or $code == 5 then "short"
  elif $code == 2 or $code == 6 then "long" else "other" end;

# Power-on hours. With `-l devstat`, smartctl takes power_on_time from the
# device statistics, which the WD Blue SSD reports as 0, so prefer ATA
# attribute 9 (its raw string starts with the hours on every disk here).
def poh: first(.ata_smart_attributes.table[]? | select(.id == 9)
               | .raw.string | capture("^(?<h>[0-9]+)").h | tonumber)
         // .power_on_time.hours;

# Every logged test as {type, state, age_hours}. ATA logs a 16-bit lifetime
# hour counter, so its age is taken modulo 65536. Some firmware (WD Blue SSD)
# logs a running test as completed at hour 0 and fills in the hour when it
# finishes; those entries are skipped.
def tests: poh as $poh
  | ((.ata_smart_self_test_log.standard.table // [])
      | map(select(.lifetime_hours > 0))
      | map({ type: kind(.type.value),
              state: ((.status.value / 16 | floor) as $n
                      | if $n == 0 then "ok"
                        elif $n >= 3 and $n <= 8 then "failed"
                        else "aborted" end),
              age_hours: (($poh % 65536) - .lifetime_hours + 65536) % 65536 }))
  + ((.nvme_self_test_log.table // [])
      | map({ type: kind(.self_test_code.value),
              state: (.self_test_result.value as $r
                      | if $r == 0 then "ok"
                        elif $r >= 5 and $r <= 7 then "failed"
                        else "aborted" end),
              age_hours: ($poh - .power_on_hours) }))
  + ([to_entries[] | select(.key | test("^scsi_self_test_[0-9]+$"))]
      | sort_by(.key | ltrimstr("scsi_self_test_") | tonumber)
      | map(.value | select(.result.value != 15))
      | map({ type: skind(.code.value),
              state: (.result.value as $r
                      | if $r == 0 then "ok"
                        elif $r >= 3 and $r <= 7 then "failed"
                        else "aborted" end),
              age_hours: ($poh - .power_on_time.hours) }));

def attr($id): first(.ata_smart_attributes.table[]? | select(.id == $id) | .raw.value) // null;
def devstat($name): first(.ata_device_statistics.pages[]?.table[]? | select(.name == $name) | .value) // null;

# Host bytes read or written over the disk's life: NVMe counts 1000-sector
# data units, ATA device statistics count logical sectors.
def host_bytes($nvme; $ata):
  if .nvme_smart_health_information_log
  then .nvme_smart_health_information_log[$nvme] * 512000
  else devstat($ata) as $s
       | if $s then $s * (.logical_block_size // 512) else null end end;

# Wear and spin counters; null where a disk has no such counter (HDDs report
# no endurance or bytes read/written, SSDs no spin-ups or head loads).
def counters: {
  power_on_hours: poh,
  start_stops: (attr(4) // .scsi_start_stop_cycle_counter.accumulated_start_stop_cycles),
  load_cycles: (attr(193) // .scsi_start_stop_cycle_counter.accumulated_load_unload_cycles),
  # SAS disks count gigabytes processed in their error counter log.
  written: (host_bytes("data_units_written"; "Logical Sectors Written")
            // (.scsi_error_counter_log.write.gigabytes_processed | if . then tonumber * 1e9 else null end)),
  read: (host_bytes("data_units_read"; "Logical Sectors Read")
         // (.scsi_error_counter_log.read.gigabytes_processed | if . then tonumber * 1e9 else null end)),
  used: (.nvme_smart_health_information_log.percentage_used
         // devstat("Percentage Used Endurance Indicator")) };

def gauge($name; $help; f):
  "# HELP \($name) \($help)", "# TYPE \($name) gauge",
  (.[] | . as $r | ($r.c | f) // empty | "\($name){\($r.l)} \(.)");

def running:
  if .nvme_self_test_log then
    (.nvme_self_test_log.current_self_test_operation.value // 0) != 0
  elif .scsi_self_test_0 then
    .scsi_self_test_0.result.value == 15
  else
    ((.ata_smart_data.self_test.status.value // 0) / 16 | floor) == 15
  end;

[ .[] | select(.serial_number and poh)
  | . as $d
  | "device=\"\(.device.name | ltrimstr("/dev/"))\",model_name=\"\(.model_name | esc)\",serial_number=\"\(.serial_number | esc)\"" as $l
  | { l: $l,
      c: counters,
      running: (if running then 1 else 0 end),
      last: [ "short", "long" ] | map(. as $t
              | first($d | tests[] | select(.type == $t and .state != "aborted"))
              | . + { l: "\($l),type=\"\($t)\"" }) } ]
| ( "# HELP smart_selftest_last_age_seconds Power-on time since the newest completed self-test of this type.",
    "# TYPE smart_selftest_last_age_seconds gauge",
    (.[].last[] | "smart_selftest_last_age_seconds{\(.l)} \(.age_hours * 3600)"),
    "# HELP smart_selftest_last_failed 1 if the newest completed self-test of this type failed.",
    "# TYPE smart_selftest_last_failed gauge",
    (.[].last[] | "smart_selftest_last_failed{\(.l)} \(if .state == "failed" then 1 else 0 end)"),
    "# HELP smart_selftest_running 1 while a self-test is in progress.",
    "# TYPE smart_selftest_running gauge",
    (.[] | "smart_selftest_running{\(.l)} \(.running)"),
    gauge("smart_disk_start_stops"; "Spin-up/spin-down cycles (ATA attribute 4)."; .start_stops),
    gauge("smart_disk_load_cycles"; "Head load/unload cycles (ATA attribute 193)."; .load_cycles),
    gauge("smart_disk_power_on_seconds"; "Power-on time over the disk's life."; .power_on_hours * 3600),
    gauge("smart_disk_written_bytes"; "Bytes written by the host over the disk's life."; .written),
    gauge("smart_disk_read_bytes"; "Bytes read by the host over the disk's life."; .read),
    gauge("smart_disk_endurance_used_percent"; "Vendor estimate of rated endurance used (NVMe, ATA device statistics)."; .used) )
