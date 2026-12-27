#!/bin/sh
# 7.4 上不能把 ttyGS0 注册为内核 console（开机打印到 late_initcall 附近必卡死），
# 因此在用户空间按 loglevel=4 等价级别（err 及以下 + warn）把 kernel 日志
# 转发到 COM15（/dev/ttyGS0）；不动 cmdline，不影响开机与屏幕显示。
# 6.18 的 cmdline 已含 console=ttyGS0（内核直接输出），跳过以免重复。
#
# 用非阻塞丢弃式转发（kmsg-console）：插着 USB 但 PC 不读 COM15 时直接丢弃
# 写不进的消息，绝不阻塞开机/运行/关机。
grep -q 'console=ttyGS0' /proc/cmdline && exit 0
TTY=/dev/ttyGS0
[ -c "$TTY" ] || exit 0
exec /usr/local/bin/kmsg-console "$TTY"
