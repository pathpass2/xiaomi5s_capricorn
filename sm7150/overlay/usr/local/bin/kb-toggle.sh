#!/bin/bash
# 音量下键切换 buffyboard 虚拟键盘（照 mi5s：音量下键 = 键盘开关）。
# sm7150 没有 hkdm 拦截按键，这里直接监听 input 设备的 KEY_VOLUMEDOWN（按下沿）。
# input_event = 24 字节：time(16) + type(2 LE) + code(2 LE) + value(4 LE)
# EV_KEY=1，KEY_VOLUMEDOWN=114

UNIT=buffyboard.service
debounced=0
while true; do
  hit=0
  for ev in /dev/input/event*; do
    [ -r "$ev" ] || continue
    line=$(dd if="$ev" bs=24 count=1 2>/dev/null | od -An -tu1 | tr -s ' \n' ' ')
    [ -z "$line" ] && continue
    set -- $line
    type=$(( ${17} + ${18} * 256 ))   # 字节 16-17 LE
    code=$(( ${19} + ${20} * 256 ))   # 字节 18-19 LE
    value=$(( ${21} + ${22} * 256 + ${23} * 65536 + ${24} * 16777216 ))
    if [ "$type" = 1 ] && [ "$code" = 114 ] && [ "$value" = 1 ]; then
      hit=1
    fi
    # 排空缓冲，避免一次按下触发多次
    dd if="$ev" bs=24 count=20 2>/dev/null > /dev/null
  done
  if [ "$hit" = 1 ] && [ "$debounced" = 0 ]; then
    if systemctl is-active --quiet "$UNIT"; then
      systemctl stop "$UNIT"
    else
      systemctl start "$UNIT"
    fi
    debounced=1
  elif [ "$hit" = 0 ]; then
    debounced=0
  fi
  sleep 0.2
done
