#!/bin/bash
# fb-boot-console: 冷启动控制台自检 + fb-restore + 诊断日志
#
# 7.4 冷启动进入用户空间、加载字体后，DPU encoder 可能停在 disabled
# （sysfs blank=0/dpms=On 但物理黑屏），需要一次完整的 fb_set_var
# (FB_ACTIVATE_FORCE) modeset 才能恢复；另外若 fbcon 未绑定到 fb0，
# 内核日志与 tty1 登录提示都不会出现在屏幕上。
# 把检查结果写入 /var/log/fb-boot-console.log，方便通过 COM15 直接定位。

LOG=/var/log/fb-boot-console.log
{
  echo "=== $(date -Is) ==="
  echo "cmdline: $(cat /proc/cmdline 2>/dev/null)"
  echo "fgconsole: $(fgconsole 2>&1)"
  for v in /sys/class/vtconsole/vtcon*; do
    [ -e "$v" ] || continue
    nm=$(cat "$v/name" 2>/dev/null)
    bd=$(cat "$v/bind" 2>/dev/null)
    echo "vtcon: $v name=$nm bind=$bd"
    case "$nm" in
      *"frame buffer"*)
        if [ "$bd" = "0" ]; then
          echo 1 > "$v/bind" 2>/dev/null && echo "REBIND: $v" || echo "REBIND FAILED: $v"
        fi
        ;;
    esac
  done
  echo "blank: $(cat /sys/class/graphics/fb0/blank 2>/dev/null)"
  echo "dpms: $(cat /sys/class/drm/card0-DSI-1/dpms 2>/dev/null)"
  echo "stty-tty1: $(stty size < /dev/tty1 2>&1)"
  echo "getty@tty1: $(systemctl is-active getty@tty1.service 2>&1)"
  echo "cursor_blink: $(cat /sys/class/graphics/fbcon/cursor_blink 2>/dev/null)"
  echo "fb-restore:"
  /usr/local/bin/fb-restore 2>&1 || echo "fb-restore FAILED rc=$?"
  echo "blank-after: $(cat /sys/class/graphics/fb0/blank 2>/dev/null)"
  echo "dmesg-tail:"
  dmesg 2>/dev/null | tail -15
} >> "$LOG" 2>&1
exit 0
