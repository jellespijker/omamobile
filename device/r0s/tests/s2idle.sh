#!/bin/sh
# SPDX-License-Identifier: MIT
# r0s suspend-to-idle test runner (device/r0s/SUSPEND.md, section 6). Runs on
# the phone as root, POSIX sh (bash or BusyBox ash). Logs go to RAM
# (/run/s2idle, or /tmp in the initramfs) and are copied to /var/log/s2idle
# after a clean wake, so a hang loses only the log, never the file system.
#
#   s2idle.sh check                  read-only: wake sources, RTC, domains, risks
#   s2idle.sh prep                   debug knobs on, journald to RAM, sync
#   s2idle.sh run NAME LEVEL [WAKE]  one sleep:
#        LEVEL  freezer | devices | platform   (pm_test, no real sleep)
#               freeze                         (real suspend-to-idle)
#        WAKE   rtc:SECONDS  (rtcwake, needs the pm/s2idle kernel)
#               key          (default: wait for Power / Volume Up / a plug)
#   s2idle.sh loop N SECONDS         N real sleeps woken by the RTC, stops on
#                                    the first failure
#   s2idle.sh done                   journald back to disk, knobs off
#
# Detach it from the SSH session, which dies with USB in the sleep:
#   systemd-run --unit=s2idle-$(date +%s) --collect /root/s2idle.sh run t1 devices
# then read /run/s2idle/latest.log after reconnecting.
set -u

P=/sys/power
if [ -w /run ] && [ -d /run/systemd ]; then L=/run/s2idle; else L=/tmp/s2idle; fi
mkdir -p "$L"
RTC=rtc0

log() { echo "s2idle: $*"; echo "s2idle: $*" > /dev/kmsg 2>/dev/null; }

dump() {	# dump TAG FILE: the state a sleep changes
  {
    echo "== $1 $(date +%T) uptime $(cut -d' ' -f1 /proc/uptime)"
    for f in success fail failed_freeze failed_prepare failed_suspend \
             failed_suspend_late failed_suspend_noirq failed_resume \
             failed_resume_early failed_resume_noirq last_failed_dev \
             last_failed_errno last_failed_step last_hw_sleep total_hw_sleep; do
      [ -r $P/suspend_stats/$f ] && echo "suspend_stats/$f: $(cat $P/suspend_stats/$f)"
    done
    echo "pm_wakeup_irq: $(cat $P/pm_wakeup_irq 2>/dev/null || echo none)"
    echo "mem_sleep: $(cat $P/mem_sleep)  pm_test: $(cat $P/pm_test 2>/dev/null)"
    for c in /sys/devices/system/cpu/cpu[0-9]*; do
      s=$c/cpuidle/state1
      [ -r $s/usage ] && echo "${c##*/} C2 usage $(cat $s/usage) rejected $(cat $s/rejected) time_us $(cat $s/time) s2idle_usage $(cat $s/s2idle_usage 2>/dev/null) s2idle_time $(cat $s/s2idle_time 2>/dev/null)"
    done
    B=/sys/class/power_supply/max170xx_battery
    [ -d $B ] && echo "battery $(cat $B/capacity)% $(cat $B/voltage_now)uV now $(cat $B/current_now)uA avg $(cat $B/current_avg)uA charge_counter $(cat $B/charge_counter 2>/dev/null)"
    [ -r /sys/class/rtc/$RTC/since_epoch ] && echo "rtc $(cat /sys/class/rtc/$RTC/since_epoch) wall $(date +%s)"
    echo "-- interrupts (wake candidates)"
    grep -E 's2mps25|max77705|gpio-keys|Volume|Hall|Flip|Cover|rtc|alarm|pcie|ufs|dwc3' /proc/interrupts
    echo "-- wakeup sources (active_count event_count wakeup_count)"
    if [ -r /sys/kernel/debug/wakeup_sources ]; then
      awk 'NR==1 || $3>0 || $4>0' /sys/kernel/debug/wakeup_sources
    fi
    if [ -r /sys/kernel/debug/pm_genpd/pm_genpd_summary ]; then
      echo "-- genpd"; grep -vE '^\s+/devices' /sys/kernel/debug/pm_genpd/pm_genpd_summary
    fi
  } > "$2" 2>&1
}

# Lines after which the test stops: storage, GPU, PCIe, oops
BAD='link startup failed|Host init failed|I/O error|SBFES|saved_err|ufshcd.*(error|failed)|EXT4-fs error|emergency_ro|Remounting filesystem read-only|amdgpu.*(timeout|hung|wedged|failed)|xclipse pm.*failed|Unable to handle|Internal error|Oops|BUG:|WARNING:|SError|Freezing of tasks failed|PM: .*(failed|error)|dpm_run_callback|PCIe.*(link down|fail)|ath11k.*(failed|timeout)'

check() {
  echo "kernel: $(uname -r)"
  echo "cmdline: $(cat /proc/cmdline)"
  echo "mem_sleep: $(cat $P/mem_sleep)   state: $(cat $P/state)"
  echo "pm_test levels: $(cat $P/pm_test 2>/dev/null)"
  for f in /sys/class/rtc/rtc*; do
    [ -d "$f" ] && echo "${f##*/}: $(cat $f/name) wakealarm:$([ -e $f/wakealarm ] && echo yes || echo NO) wakeup:$(cat $f/device/power/wakeup 2>/dev/null)"
  done
  echo "-- wake-capable devices (power/wakeup = enabled)"
  for w in $(find /sys/devices -path '*/power/wakeup' 2>/dev/null); do
    [ "$(cat $w 2>/dev/null)" = enabled ] && echo "  ${w%/power/wakeup}"
  done
  echo "-- keys and PMIC interrupt"
  for d in /sys/bus/platform/drivers/s2mps25-acpm-keys/*/; do
    [ -r "$d/irq_stats" ] && echo "  s2mps25-keys: $(cat $d/irq_stats)"
  done
  grep -E 's2mps25-irq|max77705|gpio-keys|rtc-alarm' /proc/interrupts
  echo "-- UFS (spm_lvl must be 5)"
  for u in /sys/bus/platform/devices/*.ufs; do
    [ -d "$u" ] && echo "  ${u##*/}: spm_lvl $(cat $u/spm_lvl) rpm_lvl $(cat $u/rpm_lvl) auto_hibern8 $(cat $u/auto_hibern8 2>/dev/null)"
  done
  for w in /sys/bus/scsi/devices/*:49488; do
    [ -d "$w" ] && echo "  wlun ${w##*/}: runtime $(cat $w/power/runtime_status) control $(cat $w/power/control) suspended_ms $(cat $w/power/runtime_suspended_time)"
  done
  echo "-- GPU"
  for f in /etc/omamobile/gpu-keep-on /etc/omamobile/gpu-off; do [ -e $f ] && echo "  $f present"; done
  echo "  g3d_off_allowed=$(cat /sys/module/exynos_pm_domains/parameters/g3d_off_allowed 2>/dev/null) sleep_off_allowed=$(cat /sys/module/exynos_pm_domains/parameters/sleep_off_allowed 2>/dev/null || echo 'n/a (old kernel)') xclipse_runpm=$(cat /sys/module/amdgpu/parameters/xclipse_runpm 2>/dev/null)"
  grep -h -E 'system sleeps|runtime pm' /sys/kernel/debug/dri/*/amdgpu_xclipse_pm 2>/dev/null | sed 's/^/  /'
  echo "-- modules that matter"
  lsmod | awk '{print $1}' | grep -E '^(ath11k_pci|ath11k|pcie_gs201|amdgpu|gs201_csis|imx374|s5k|abox|snd_soc_exynos2200_slif|nxp_nci|hci_uart|btqca|s2mps25_acpm_keys|rtc_s2mps25_acpm|max77705_usbc|cs40l26)' | tr '\n' ' '; echo
  echo "-- services that matter"
  for s in neard bluetooth NetworkManager iio-sensor-proxy; do
    printf '  %s=%s' "$s" "$(systemctl is-active $s 2>/dev/null)"
  done; echo
  echo "-- mounts"
  findmnt -n -t ext4,vfat,f2fs,btrfs -o TARGET,SOURCE,OPTIONS 2>/dev/null
}

prep() {
  echo 1 > $P/pm_print_times
  echo 1 > $P/pm_debug_messages 2>/dev/null
  # serialize device callbacks so a hang points at one device
  echo 0 > $P/pm_async
  echo 1 > /proc/sys/kernel/sysrq
  command -v journalctl >/dev/null && journalctl --relinquish-var
  sync
  log "prep done: pm_print_times=1 pm_async=0, journald in /run, synced"
}

done_() {
  echo 0 > $P/pm_print_times
  echo 0 > $P/pm_debug_messages 2>/dev/null
  echo 1 > $P/pm_async
  echo none > $P/pm_test 2>/dev/null
  command -v journalctl >/dev/null && journalctl --flush
  sync
  log "done: knobs back, journald on disk"
}

run() {	# run NAME LEVEL [WAKE]
  name=$1 level=$2 wake=${3:-key}
  f=$L/$name-$(date +%H%M%S).log
  log "START $name level=$level wake=$wake"
  dump before "$f.before"
  sync; sync
  echo "$(date +%T) $name: $level, $wake" > "$f"
  t0=$(cut -d' ' -f1 /proc/uptime); r0=$(cat /sys/class/rtc/$RTC/since_epoch 2>/dev/null || echo 0)
  case $level in
    freezer|devices|platform)
      echo "$level" > $P/pm_test || { log "no pm_test $level"; return 2; }
      echo freeze > $P/state; rc=$?
      echo none > $P/pm_test ;;
    freeze)
      echo none > $P/pm_test 2>/dev/null
      case $wake in
        rtc:*) rtcwake -d $RTC -m freeze -s "${wake#rtc:}"; rc=$? ;;
        *) echo freeze > $P/state; rc=$? ;;
      esac ;;
    *) log "unknown level $level"; return 2 ;;
  esac
  t1=$(cut -d' ' -f1 /proc/uptime); r1=$(cat /sys/class/rtc/$RTC/since_epoch 2>/dev/null || echo 0)
  log "END $name rc=$rc uptime +$(awk "BEGIN{print $t1-$t0}")s rtc +$((r1 - r0))s wake_irq=$(cat $P/pm_wakeup_irq 2>/dev/null || echo none)"
  sleep 3	# let resume work (UFS, USB, Wi-Fi) log its lines
  dump after "$f.after"
  dmesg | awk -v n="START $name level=" 'index($0, n) {p=1} p' > "$f.dmesg"
  {
    echo "rc=$rc uptime_delta=$(awk "BEGIN{print $t1-$t0}") rtc_delta=$((r1 - r0))"
    echo "wake irq: $(cat $P/pm_wakeup_irq 2>/dev/null || echo none) $(awk -v i="$(cat $P/pm_wakeup_irq 2>/dev/null):" '$1 == i {$1=""; print}' /proc/interrupts)"
    grep -E 'PM: suspend (entry|exit)|PM: (Preparing|Suspending|Resuming|Waking)|suspend-to-idle|s2idle|Freezing|Restarting tasks|pm_test|wakeup|Triggering wakeup|PM: .*callback|ufs|amdgpu|ath11k|pcie|dwc3' "$f.dmesg" | tail -60
    echo "-- bad lines"
    grep -E "$BAD" "$f.dmesg" || echo "none"
  } >> "$f"
  ln -sf "$f" $L/latest.log
  if grep -qE "$BAD" "$f.dmesg" || [ "$rc" != 0 ]; then
    log "FAIL $name (see $f)"; res=1
  else
    log "PASS $name"; res=0
  fi
  # copy to disk only after a clean wake and only if the root is writable
  if [ $res = 0 ] && [ -d /var/log ] && touch /var/log/.s2idle-w 2>/dev/null; then
    rm -f /var/log/.s2idle-w; mkdir -p /var/log/s2idle; cp "$f"* /var/log/s2idle/; sync
  fi
  return $res
}

case ${1:-} in
  check) check ;;
  prep) prep ;;
  run) shift; run "$@" ;;
  loop)
    n=${2:?count} s=${3:?seconds} i=1
    while [ $i -le "$n" ]; do
      run "loop$i" freeze "rtc:$s" || { log "loop stopped at $i"; exit 1; }
      sleep 10; i=$((i + 1))
    done ;;
  done) done_ ;;
  *) sed -n '2,24p' "$0"; exit 2 ;;
esac
