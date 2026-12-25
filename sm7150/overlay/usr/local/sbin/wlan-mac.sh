#!/bin/sh
# ath10k_snoc (WCN3990) 无 nvmem、设备树无 local-mac-address，每次 probe 会随机生成 MAC。
# 由 udev 在内核注册 wlan0（此时 DOWN）时调用，从 SoC 序列号派生固定本地管理单播 MAC。
# 只改 wlan0 链路层地址，不碰内核/驱动/NetworkManager/显示/按键等其他功能。
s=$(cat /sys/devices/soc0/serial_number 2>/dev/null)
case "$s" in
  ''|*[!0-9]*) exit 0 ;;
esac
mac=$(printf '02:%02x:%02x:%02x:%02x:%02x' \
  $(( (s >> 24) & 255 )) $(( (s >> 16) & 255 )) \
  $(( (s >> 8) & 255 )) $(( s & 255 )) 0)
exec /sbin/ip link set dev wlan0 address "$mac" 2>/dev/null
