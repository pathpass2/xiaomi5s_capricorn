#!/bin/bash
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

echo "=========== APT 源 ==========="
# APT 自动重试（慢速/抖动网络；单文件下载由 Acquire::Retries 自动重试）
mkdir -p /etc/apt/apt.conf.d
cat > /etc/apt/apt.conf.d/99-retries <<'APT'
Acquire::Retries "10";
Acquire::http::Timeout "30";
Acquire::https::Timeout "30";
APT
apt_update_retry() {
  local i
  for i in 1 2 3 4 5; do
    apt-get update && return 0
    echo "::warning::apt-get update failed ($i/5), retry in 5s"
    sleep 5
  done
  return 1
}
apt_install_retry() {
  local i
  for i in 1 2 3; do
    apt-get install -y --no-install-recommends "$@" && return 0
    echo "::warning::apt-get install failed ($i/3), retry in 5s: $*"
    rm -rf /var/lib/dpkg/lock* /var/cache/apt/archives/partial/* 2>/dev/null || true
    sleep 5
  done
  return 1
}
if ! apt_update_retry; then
  sed -i "s|http://${APT_MIRROR}/ubuntu-ports/|http://ports.ubuntu.com/ubuntu-ports/|g" /etc/apt/sources.list
  apt_update_retry
fi
# 阻止 snapd 被安装（pin 不影响 netplan.io）
cat > /etc/apt/preferences.d/nosnap.pref <<'PREF'
Package: snapd
Pin: release a=*
Pin-Priority: -10
PREF
# 绝不 hold/pin netplan.io：network-manager 依赖 netplan.io (>= 1.2~)
# 预建 kvm 组，消除 systemd-tmpfiles 警告
getent group kvm >/dev/null 2>&1 || groupadd --system kvm 2>/dev/null || addgroup --system kvm 2>/dev/null || true

echo "=========== 基础软件包 ==========="
apt_install_retry \
  locales tzdata console-setup kbd fonts-dejavu \
  sudo vim nano less curl wget ca-certificates \
  openssh-server openssh-client vsftpd psmisc \
  network-manager wpasupplicant wireless-regdb rfkill iw ifupdown \
  bluez bluez-tools bluetooth \
  linux-base kmod initramfs-tools \
  usbutils i2c-tools ethtool net-tools iputils-ping pciutils \
  chrony zram-tools htop fdisk util-linux-extra \
  lrzsz device-tree-compiler \
  libpam-systemd zip unzip bzip2 busybox ncurses-term \
  libinih1 language-pack-zh-hans apt-transport-https software-properties-common \
  libevdev2 libinput10 libxkbcommon0 \
  build-essential git pkg-config libudev-dev

# 控制台字体：在 console-setup 自带 Lat15-VGA32x16 基础上追加 256 个 Braille
# 盲文字形（U+2800-28FF）。fastfetch 的 ASCII 图就是盲文点阵，原字体没有这些
# 字形会显示乱码；覆盖同名文件后 setupcon/console-font.service 无需改配置即可生效。
echo "=========== 控制台字体（VGA 16x32 + Braille 盲文点阵）==========="
mkdir -p /usr/share/consolefonts
cp -f /tmp/consolefonts/Lat15-VGA32x16.psf.gz /usr/share/consolefonts/Lat15-VGA32x16.psf.gz
[ "$(stat -c%s /usr/share/consolefonts/Lat15-VGA32x16.psf.gz)" -gt 4000 ] \
  || { echo "::error::含 Braille 的 Lat15-VGA32x16.psf.gz 未铺入（大小异常）"; exit 1; }

echo "=========== Docker（同 mi5s：阿里云 docker-ce 源）==========="
apt-get remove -y docker docker-engine docker-ce docker.io containerd runc || true
curl -fsSL https://mirrors.ustc.edu.cn/docker-ce/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/trusted.gpg.d/docker.gpg
echo "deb [arch=arm64] https://mirrors.ustc.edu.cn/docker-ce/linux/ubuntu noble stable" > /etc/apt/sources.list.d/docker.list
apt_update_retry
apt_install_retry docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
# 独立 docker-compose 命令（最新 aarch64 静态二进制，与 `docker compose` 插件并存）
curl -fsSL --retry 5 --connect-timeout 30 \
  -o /usr/local/bin/docker-compose \
  "https://github.com/docker/compose/releases/latest/download/docker-compose-linux-aarch64" \
  || { echo "::error::docker-compose-linux-aarch64 下载失败"; exit 1; }
chmod 755 /usr/local/bin/docker-compose
[ "$(stat -c%s /usr/local/bin/docker-compose)" -gt 10000000 ] \
  || { echo "::error::docker-compose 文件过小"; exit 1; }
head -c 4 /usr/local/bin/docker-compose | od -An -tx1 | grep -q '7f 45 4c 46' \
  || { echo "::error::docker-compose 不是 ELF 可执行文件"; exit 1; }

echo "=========== WiFi / 蓝牙守护组件（仓库预编译 deb，实测可用）==========="
# 5 个 arm64 deb（qrtr / libqrtr1 / rmtfs / pd-mapper / tqftpserv）——
# Ubuntu 仓库没有这些包，源码编译不稳；用你验证过的预编译 deb（dpkg 安装，
# 自带 systemd unit + libqrtr1 依赖）
for f in /tmp/wifi-debs/*.deb; do
  dpkg -i "$f" 2>/dev/null || echo "WARN: dpkg $f failed"
done
depmod -a 2>/dev/null || true
for s in qrtr-ns rmtfs pd-mapper tqftpserv; do
  systemctl enable "$s.service" 2>/dev/null || true
done
command -v qrtr-ns >/dev/null && command -v rmtfs >/dev/null && command -v pd-mapper >/dev/null && command -v tqftpserv >/dev/null             || { echo "::error::WiFi 组件没装上（qrtr-ns/rmtfs/pd-mapper/tqftpserv 缺失）"; exit 1; }

echo "=========== bootmac ==========="
# 与实测可正常运行的 sm7150 / Fedora 系统保持一致：
# 用非模板 bootmac-bluetooth.service（ExecStart=/usr/bin/bootmac --bluetooth,
# PartOf=bluetooth.target, WantedBy=bluetooth.target），由 bluetooth.target.wants 软链触发。
# 不使用 pmos 的 udev rules —— 实测正常系统里并没有装 90-bootmac*.rules。
git clone --depth 1 https://gitlab.postmarketos.org/postmarketOS/bootmac.git /tmp/bootmac
install -m 755 /tmp/bootmac/bootmac /usr/bin/bootmac
cat > /lib/systemd/system/bootmac-bluetooth.service <<'SERVICE'
[Unit]
Description=Set Bluetooth Mac Address
PartOf=bluetooth.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/bootmac --bluetooth

[Install]
WantedBy=bluetooth.target
SERVICE
mkdir -p /etc/systemd/system/bluetooth.target.wants
ln -sf /lib/systemd/system/bootmac-bluetooth.service /etc/systemd/system/bluetooth.target.wants/bootmac-bluetooth.service

echo "=========== 内核 deb 包（小米5s 方法：dpkg 安装 headers/image/libc-dev）==========="
dpkg -i /tmp/debs/linux-libc-dev-*.deb 2>/dev/null || true
dpkg -i /tmp/debs/linux-image-*.deb 2>/dev/null || true
dpkg --configure -a || true
dpkg -i /tmp/debs/linux-headers-*.deb
dpkg --configure -a || true
# 断言 headers deb 装上了（/usr/src/linux-headers-$KVER 必须存在——
# /lib/modules/$KVER/build 符号链接指向它，缺失则编译第三方模块失败）
test -d "/usr/src/linux-headers-$KVER" \
  || { echo "::error::headers deb 未装上 /usr/src/linux-headers-$KVER"; exit 1; }
ls -l /usr/src/

echo "=========== 内核模块 / 固件 ==========="
cp -a /tmp/modules/lib/modules/. /lib/modules/
# build 软链修正：modules_install 默认指向构建机源码路径 /home/runner/work/_temp/kernel，
# 设备上不存在；必须指向 headers deb 的安装路径 /usr/src/linux-headers-$KVER
# （无论该目录当前是否存在，软链都要这样对应，装了 headers 后即可编译外部模块）。
rm -rf "/lib/modules/$KVER/build"
ln -s "/usr/src/linux-headers-$KVER" "/lib/modules/$KVER/build"
depmod -a "$KVER" || true
cp -a /tmp/fwusr/lib/firmware/. /lib/firmware/
mkdir -p /usr/share && cp -a /tmp/fwusr/share/. /usr/share/ 2>/dev/null || true

echo "=========== /sbin/init 软链（缺失会导致内核 panic 黑屏）==========="
# ubuntu base 默认应带 /sbin/init -> /usr/lib/systemd/systemd（/sbin 是 usr/sbin 的软链），
# 但本构建链只装了 systemd-timesyncd 子包、未生成该软链，导致内核挂载 rootfs 后
# 找不到 init 直接 panic（黑屏、串口无输出、USB gadget 不枚举）。这里显式补上。
mkdir -p /usr/sbin
ln -sfn /usr/lib/systemd/systemd /usr/sbin/init
test -e /sbin/init || { echo "::error::/sbin/init 软链创建失败"; exit 1; }

echo "=========== 用户与登录 ==========="
if ! id "$USER_NAME" >/dev/null 2>&1; then useradd -m -s /bin/bash "$USER_NAME"; fi
echo "${USER_NAME}:1234" | chpasswd
echo "root:1234" | chpasswd
for g in sudo video input audio dialout plugdev docker; do
  getent group "$g" >/dev/null && usermod -aG "$g" "$USER_NAME" || true
done
echo "${USER_NAME} ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/${USER_NAME}"
chmod 440 "/etc/sudoers.d/${USER_NAME}"
install -d -m 700 -o "$USER_NAME" -g "$USER_NAME" "/home/${USER_NAME}/.ssh"
install -m 600 -o "$USER_NAME" -g "$USER_NAME" /dev/null "/home/${USER_NAME}/.ssh/authorized_keys"
install -d /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-local.conf <<'SSHCONF'
PasswordAuthentication yes
PermitRootLogin yes
SSHCONF
mkdir -p /etc/systemd/system/getty@tty1.service.d
cat > /etc/systemd/system/getty@tty1.service.d/override.conf <<'GETTY'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin root --noclear %I $TERM
GETTY
# ttyGS0（USB gadget 串口 / COM15）：直接起交互 bash，不再走 agetty --autologin + login。
# 2026-12-26 实测结论（屏幕虚拟键盘 / SSH 触发 reboot 卡 20~90s 的根因）：
#  1) 旧方案 login+bash 属于 logind 会话（session-N.scope）。PC 没开 COM15 读串口时，
#     ttyGS0 输出缓冲早已被 kmsg-console 的日志写满；bash 退出时恢复 terminal 设置的
#     set_termios 要等 tty 输出排空，直接阻塞在 tty 写队列里。SIGHUP 杀不掉，logind 报
#     "Failed to abandon session scope ... Connection timed out"，systemd 等 session stop
#     最长 90s（屏幕截图里的 "(51s / 1min 30s) Job session-3.scope/stop"）。
#     改成 bash 直接当 MainPID（无 login/PAM，不产生 logind 会话）即可根治。
#  2) PC 没读 COM15 时串口输出缓冲是满的，任何写 ttyGS0 的进程都会卡在 write。
#     serial-getty 停止时 SIGHUP 给 bash，但 bash 在等前台 fastfetch（fastfetch 卡在
#     tty write），结果 stop 拖 15.4s（超时被 SIGKILL）。bash.bashrc 已排除 ttyGS0 不跑
#     fastfetch，这里再保留 TimeoutStopSec=3 兜底，避免关机被串口拖住。
#  3) 2026-12-27：主线 7.4 已带 shutdown-only 内核补丁
#     （0003-sm7150-shutdown-ttygs0-master.patch），可安全恢复 readline：
#     COM15 的退格/上键历史都正常。但 readline 退出时 tcsetattr(TCSADRAIN)
#     会等 ttyGS0 输出排空，PC 没读 COM15 时会在内核里卡死（shutdown_bypass
#     也救不了），因此额外用 LD_PRELOAD 仅对 ttyGS0 降级为 TCSANOW（实测
#     stop 0.05s、无孤儿进程，屏幕输入 reboot 正常）。
#     6.18 内核未打 0003 补丁（gs_close 仍等 15s），保持 --noediting 不动。
mkdir -p /etc/systemd/system/serial-getty@ttyGS0.service.d
SERIES_READLINE=0
case "${KVER:-}" in
  7.*|8.*|9.*) SERIES_READLINE=1 ;;
esac
# kmsg-console：非阻塞丢弃式转发内核 err/warn 到 COM15，取代阻塞的 dmesg -w >> ttyGS0
# （master 与 6.18 都需要：journald.conf 已 ForwardToConsole=no，内核日志靠它转发）
test -f /usr/local/src/kmsg-console.c || { echo "::error::缺 kmsg-console.c"; exit 1; }
gcc -O2 -Wall -Wextra -o /usr/local/bin/kmsg-console /usr/local/src/kmsg-console.c
chmod 755 /usr/local/bin/kmsg-console
if [ "$SERIES_READLINE" = 1 ]; then
cat > /etc/inputrc.serial <<'INPUTRC'
# COM15 /dev/ttyGS0 专用 readline 配置：兼容 PuTTY / Windows Terminal / MobaXterm
set input-meta on
set output-meta on
set convert-meta off
set enable-bracketed-paste off
set bell-style none
$if mode=emacs
"\C-h": backward-delete-char
"\177": backward-delete-char
"\e[A": previous-history
"\e[B": next-history
"\e[C": forward-char
"\e[D": backward-char
"\eOA": previous-history
"\eOB": next-history
"\eOC": forward-char
"\eOD": backward-char
"\e[1~": beginning-of-line
"\e[H": beginning-of-line
"\e[7~": beginning-of-line
"\e[4~": end-of-line
"\e[F": end-of-line
"\e[8~": end-of-line
"\e[3~": delete-char
"\e[2~": quoted-insert
"\e[1;5C": forward-word
"\e[1;5D": backward-word
"\e[5C": forward-word
"\e[5D": backward-word
"\e\e[C": forward-word
"\e\e[D": backward-word
$endif
INPUTRC
# readline 退出时 tcsetattr(TCSADRAIN) 会等 ttyGS0 输出排空；PC 没读 COM15 时
# 该等待在内核里卡死（shutdown_bypass 也救不了），用 LD_PRELOAD 仅对 ttyGS0
# 降级为 TCSANOW，并把 ttyGS0 的 write 临时设为 O_NONBLOCK（队列满就丢弃）：
# 保留完整行编辑/历史，插不插 USB、PC 读不读 COM15 都不卡。
test -f /usr/local/src/serial-tcsetattr-now.c || { echo "::error::缺 serial-tcsetattr-now.c"; exit 1; }
gcc -shared -fPIC -O2 -Wall -o /usr/local/lib/libserial-tcsetattr-now.so /usr/local/src/serial-tcsetattr-now.c -ldl
chmod 644 /usr/local/lib/libserial-tcsetattr-now.so
cat > /etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf <<'GETTY0'
[Service]
Type=simple
Environment=HOME=/root
Environment=USER=root
Environment=LOGNAME=root
Environment=SHELL=/bin/bash
Environment=TERM=xterm
Environment=INPUTRC=/etc/inputrc.serial
Environment=LD_PRELOAD=/usr/local/lib/libserial-tcsetattr-now.so
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=
ExecStart=/bin/bash -i
StandardInput=tty
StandardOutput=tty
StandardError=tty
TTYReset=no
TTYVHangup=no
TTYVTDisallocate=no
KillSignal=SIGHUP
TimeoutStopSec=3
Restart=always
RestartSec=1
GETTY0
else
cat > /etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf <<'GETTY0'
[Service]
Type=simple
Environment=HOME=/root
Environment=USER=root
Environment=LOGNAME=root
Environment=SHELL=/bin/bash
Environment=TERM=vt100
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=
ExecStart=/bin/bash --noediting -i
StandardInput=tty
StandardOutput=tty
StandardError=tty
TTYReset=no
TTYVHangup=no
TTYVTDisallocate=no
KillSignal=SIGHUP
TimeoutStopSec=3
Restart=always
RestartSec=1
GETTY0
fi
# /root/.bashrc 的 OSC 0 窗口标题转义在简陋串口终端里会显示成乱码，串口跳过
sed -i '/\\e]0;/s/^[[:space:]]*PS1="/[ "$(tty 2>\/dev\/null)" != \/dev\/ttyGS0 ] \&\& PS1="/' /root/.bashrc

echo "=========== 网络 / 时区 ==========="
echo "redmik20" > /etc/hostname
grep -q "127.0.1.1" /etc/hosts || echo "127.0.1.1 redmik20" >> /etc/hosts
# 用 netplan 配置网络（Ubuntu Server 标准），renderer=NetworkManager，
# 因此 netplan 与 nmcli 都可用；不再手写 keyfile
mkdir -p /etc/netplan
cat > /etc/netplan/00-ethernet.yaml <<'NP'
network:
  version: 2
  renderer: NetworkManager
  ethernets:
    wired:
      match:
        name: "e*"
      dhcp4: true
      dhcp6: true
NP
chmod 600 /etc/netplan/00-ethernet.yaml
# 时区 + 阿里云 NTP：chrony 替换 systemd-timesyncd，开机联网后自动校准（makestep 立即纠正偏差）
ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
echo Asia/Shanghai > /etc/timezone
cat > /etc/chrony/chrony.conf <<'CHRONY'
# 阿里云 NTP（Asia/Shanghai）
server ntp.aliyun.com iburst
server ntp1.aliyun.com iburst
server ntp2.aliyun.com iburst
server ntp3.aliyun.com iburst
server ntp4.aliyun.com iburst

driftfile /var/lib/chrony/chrony.drift
logdir /var/log/chrony
rtcsync
makestep 1 3
CHRONY
[ -s /etc/chrony/chrony.conf ] || { echo "::error::chrony.conf 写入失败"; exit 1; }
grep -q 'ntp.aliyun.com' /etc/chrony/chrony.conf || { echo "::error::chrony 未配置阿里云 NTP"; exit 1; }
for loc in zh_CN.UTF-8 en_US.UTF-8; do
  grep -q "^$loc" /etc/locale.gen || echo "$loc UTF-8" >> /etc/locale.gen
done
locale-gen
update-locale LANG=zh_CN.UTF-8 LC_TIME=zh_CN.UTF-8

# USB gadget：COM15（VID_0525&PID_A4A7，/dev/ttyGS0）由内核内建 g_serial 在 boot 阶段
# 占用 UDC 提供，实测稳定。12-24 曾尝试禁用 g_serial 改走 configfs g1（VID_1D6B&PID_0104），
# 结果 Windows 上 usbccgp CM_PROB_FAILED_START，COM15/USB 串口全部消失；故保留下面的
# configfs 脚本备用但**不再 enable usb-gadget.service**，避免与 g_serial 抢 UDC。
cat > /usr/local/sbin/usb-gadget.sh <<'UGAD'
#!/bin/sh
set -e
modprobe libcomposite 2>/dev/null || true
mountpoint -q /sys/kernel/config || mount -t configfs none /sys/kernel/config 2>/dev/null || true
G=/sys/kernel/config/usb_gadget/g1
mkdir -p /sys/kernel/config/usb_gadget
# 之前失败启动可能留下半成品 g1：先解绑再清理（目录必须按 configfs 顺序 rmdir）
if [ -d "$G" ]; then
  [ -e "$G/UDC" ] && echo "" > "$G/UDC" 2>/dev/null || true
  rm -f "$G/configs/c.1/acm.usb0" 2>/dev/null || true
  rmdir "$G/functions/acm.usb0" "$G/configs/c.1/strings/0x409" "$G/configs/c.1" "$G/strings/0x409" "$G" 2>/dev/null || true
fi
mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" "$G/functions/acm.usb0"
echo 0x1d6b > "$G/idVendor"
echo 0x0104 > "$G/idProduct"
echo 0x0100 > "$G/bcdDevice"
echo 0x0200 > "$G/bcdUSB"
echo "Redmi K20" > "$G/strings/0x409/manufacturer"
echo "sm7150" > "$G/strings/0x409/product"
# configfs 内符号链接用相对路径（相对 gadget 根目录）
( cd "$G" && ln -sfn functions/acm.usb0 configs/c.1/acm.usb0 )
echo 1 > "$G/configs/c.1/MaxPower"
UDC=$(ls /sys/class/udc 2>/dev/null | head -n1)
[ -n "$UDC" ] && echo "$UDC" > "$G/UDC"
# 等 ttyGS0 /dev 节点出现（最多 5s）
i=0
while [ ! -e /dev/ttyGS0 ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
exit 0
UGAD
chmod +x /usr/local/sbin/usb-gadget.sh
cat > /etc/systemd/system/usb-gadget.service <<'UGSVC'
[Unit]
Description=USB gadget composite (configfs acm ttyGS0)
After=local-fs.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/usb-gadget.sh
[Install]
WantedBy=multi-user.target
UGSVC

echo "=========== 开机自启 ==========="
systemctl disable systemd-timesyncd 2>/dev/null || true
systemctl disable usb-gadget.service 2>/dev/null || true
systemctl enable ssh NetworkManager chrony bluetooth.service console-keys.service serial-getty@ttyGS0.service ttygs0-shutdown.service
for s in qrtr-ns.service rmtfs.service pd-mapper.service tqftpserv.service bootmac-bluetooth.service; do
  systemctl enable "$s" 2>/dev/null || true
done
mkdir -p /etc/systemd/system-preset
cat > /etc/systemd/system-preset/00-local-enable.preset <<'PRESET'
enable qrtr-ns.service
enable rmtfs.service
enable pd-mapper.service
enable tqftpserv.service
enable bootmac-bluetooth.service
enable bluetooth.service
PRESET

echo "=========== initramfs / 看门狗接管 ==========="
sed -i 's/^COMPRESS=.*/COMPRESS=gzip/' /etc/initramfs-tools/initramfs.conf 2>/dev/null || true
# 根因：XBL/ABL 在交棒前已启用 APSS 看门狗（约 30s）。qcom_wdt 以前是 =m，只能等 udev coldplug
# modprobe（rootfs 阶段 ~4.6s；或 initramfs 的 scripts/init-top/udev 先全量 trigger+settle 之后才轮到它），
# 经常已经超过看门狗 deadline → 硬件直接复位（内核无 oops/panic、无 ramoops，只有少数几次启动能赢下竞态）。
# 现在内核 defconfig 设 CONFIG_QCOM_WDT=y（内建）：驱动在 device_initcall 阶段（内核 ~1s）就 probe，
# 发现看门狗在跑立即重设 30s 并交给 watchdog core 每 15s 喂狗，完全不依赖 initramfs/udev 时序。
WDT_BUILTIN=0
if grep -qE 'qcom[-_]wdt\.ko' "/lib/modules/$KVER/modules.builtin" 2>/dev/null; then
  WDT_BUILTIN=1
fi
echo "qcom_wdt builtin=$WDT_BUILTIN"
if [ "$WDT_BUILTIN" = "1" ]; then
  # 内建：不需要（也不应该）列进 initramfs 模块列表，否则 mkinitramfs 找不到 .ko 会告警/失败
  [ -f /etc/initramfs-tools/modules ] \
    && sed -i '/^[[:space:]]*qcom_wdt[[:space:]]*$/d' /etc/initramfs-tools/modules || true
else
  # 回退路径（=m）：仍走 initramfs load_modules 在挂根前 modprobe
  grep -qx 'qcom_wdt' /etc/initramfs-tools/modules 2>/dev/null || echo 'qcom_wdt' >> /etc/initramfs-tools/modules
fi
update-initramfs -c -k "$KVER"
# 注意：新版 mkinitramfs（0.14x+）产出的是多段拼接 initrd（未压缩 cpio + 压缩 cpio），
# 直接用 zcat 从文件头解压会失败；必须用 unmkinitramfs 解出全部段。
rm -rf /tmp/imchk && mkdir -p /tmp/imchk
if command -v unmkinitramfs >/dev/null 2>&1; then
  unmkinitramfs /boot/initrd.img-"$KVER" /tmp/imchk
else
  zcat /boot/initrd.img-"$KVER" | cpio -id --quiet 2>/dev/null || true
fi
if [ "$WDT_BUILTIN" = "1" ]; then
  # 内建：确认 initrd 携带的 modules.builtin 里有 qcom-wdt（与构建内核同一次 modules_install，可证内建生效）
  BI="$(find /tmp/imchk -path '*/modules.builtin' -type f | head -n1)"
  echo "initramfs modules.builtin: ${BI:-<missing>}"
  grep -qE 'qcom[-_]wdt\.ko' "$BI" 2>/dev/null \
    || { echo "::error::initrd modules.builtin 缺 qcom-wdt（CONFIG_QCOM_WDT 应为 y）"; exit 1; }
  echo "qcom_wdt 已内建：device_initcall 阶段直接接管看门狗，无需 initramfs 加载模块"
else
  lsinitramfs /boot/initrd.img-"$KVER" > /tmp/initrd.list 2>/dev/null || true
  # 注意模块文件名用连字符 qcom-wdt.ko（modprobe 名才是 qcom_wdt）
  grep -qE 'qcom[-_]wdt\.ko' /tmp/initrd.list || { echo "::error::initramfs 缺 qcom-wdt.ko"; exit 1; }
  rm -f /tmp/initrd.list
  # 只在 initrd 里存在 .ko 不够：必须确认 conf/modules 里列了 qcom_wdt，load_modules 才会挂根前 modprobe
  CONF_MODULES="$(find /tmp/imchk -path '*/conf/modules' -type f | head -n1)"
  echo "initramfs conf/modules: ${CONF_MODULES:-<missing>}"
  cat "$CONF_MODULES" 2>/dev/null || true
  grep -qE '^[[:space:]]*qcom[-_]wdt([[:space:]]|$)' "$CONF_MODULES" 2>/dev/null \
    || { echo "::error::initramfs conf/modules 未包含 qcom_wdt（看门狗无法在挂根前接管）"; exit 1; }
fi
rm -rf /tmp/imchk
# 兜底：rootfs 也声明 modules-load（内建时 modprobe 为空操作/成功，无害）
mkdir -p /etc/modules-load.d
echo qcom_wdt > /etc/modules-load.d/qcom-wdt.conf
# initramfs 拷进 boot staging 在 runner 侧做（chroot 内无 $MNT/$BOOT_BUILD 变量）

echo "=========== 收尾配置：扩容 / 虚拟键盘 / fastfetch（提前到断言之前）==========="
# 这些原本放在脚本最末尾，断言或 initramfs 一步 exit 就被整段跳过，
# 实测最新 release 能启动但缺 fastfetch/motd/扩容。提前到此处确保一定执行。
# 注意：Ubuntu 自带 /etc/sysctl.d/10-console-messages.conf 会把 kernel.printk 设回 4 4 1 7，
# 覆盖命令行 loglevel=3 与 quiet-console.service，必须用 99- 前缀把它改回 3 4 1 7。
mkdir -p /etc/sysctl.d
printf 'kernel.printk = 3 4 1 7\n' > /etc/sysctl.d/99-quiet-console.conf
[ -f /etc/sysctl.d/10-console-messages.conf ] \
  && sed -i 's/^[[:space:]]*kernel\.printk.*/kernel.printk = 3 4 1 7/' /etc/sysctl.d/10-console-messages.conf || true

# --- 虚拟键盘按键守护：C 版本源码在 overlay /usr/local/src/kb-toggle.c ---
test -f /usr/local/src/kb-toggle.c || { echo "::error::缺 kb-toggle.c"; exit 1; }
gcc -O2 -Wall -o /usr/local/bin/kb-toggle /usr/local/src/kb-toggle.c
chmod 755 /usr/local/bin/kb-toggle
# 屏幕亮着且 30 秒无本地输入（按键/触摸/虚拟键盘 uinput）自动息屏，复用 screenctl off
test -f /usr/local/src/screen-idle.c || { echo "::error::缺 screen-idle.c"; exit 1; }
gcc -O2 -Wall -o /usr/local/bin/screen-idle /usr/local/src/screen-idle.c
chmod 755 /usr/local/bin/screen-idle
cat > /etc/systemd/system/screen-idle.service <<'SIDLE'
[Unit]
Description=Auto blank screen after 30s of no local input
# 不能写 After=multi-user.target：本单元 WantedBy=multi-user.target，会变成
# 等所有 multi-user 单元起完才启动，无谓拖慢开机后的自动息屏。
# 不能用 ConditionPathExists=/dev/fb0：显示驱动若在启动时还未注册 fb0，
# 条件会让服务被跳过且不再重试（mi5s 实测息屏失效）；改为 ExecStartPre 等待。
After=systemd-user-sessions.service kb-toggle.service
Before=shutdown.target
Conflicts=shutdown.target

[Service]
Type=simple
ExecStartPre=/bin/sh -c 'i=0; while [ ! -e /dev/fb0 ] && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done; [ -e /dev/fb0 ]'
ExecStart=/usr/local/bin/screen-idle 30
Restart=on-failure
RestartSec=2
User=root

[Install]
WantedBy=multi-user.target
SIDLE
systemctl enable screen-idle.service
# 亮屏强制 fb_set_var(FB_ACTIVATE_FORCE)：7.4 上仅写 fb0/blank=0 不会重新使能 DPU encoder
test -f /usr/local/src/fb-restore.c || { echo "::error::缺 fb-restore.c"; exit 1; }
gcc -O2 -Wall -o /usr/local/bin/fb-restore /usr/local/src/fb-restore.c
chmod 755 /usr/local/bin/fb-restore
chmod 755 /usr/local/sbin/fb-boot-console.sh
# 7.4 冷启动：用户空间切控制台/加载字体后 DPU encoder 可能停在 disabled（sysfs on 但黑屏），
# 且 fbcon 偶发未绑定到 fb0；开机做控制台自检 + 必要时重新 bind fbcon + 一次完整
# fb_set_var(FB_ACTIVATE_FORCE) modeset，结果写入 /var/log/fb-boot-console.log。
cat > /etc/systemd/system/fb-restore.service <<'FBRSVC'
[Unit]
Description=Boot console self-check and force full fbdev modeset
After=console-font.service console-keys.service systemd-vconsole-setup.service
ConditionPathExists=/dev/fb0

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=-/usr/local/sbin/fb-boot-console.sh

[Install]
WantedBy=multi-user.target
FBRSVC
systemctl enable fb-restore.service
# 显式确保 tty1 自动登录 getty 启用（screen 控制台入口）
systemctl enable getty@tty1.service
chmod 755 /usr/local/bin/screenctl
# reboot 包装：黑屏状态下直接 reboot 会偶发关机早期整机静默卡死，先 screenctl wake 再重启
chmod 755 /usr/local/sbin/reboot
chmod 755 /usr/local/sbin/console-keys
chmod 755 /usr/local/sbin/kmsg-console.sh
chmod 755 /usr/local/bin/kmsg-console
chmod 755 /usr/local/sbin/wlan-mac.sh
chmod 755 /usr/bin/buffyboard
# 息屏/假亮时按音量下要先真正点亮屏幕（screenctl on，含 fb-restore）再画键盘
grep -q '^ExecStartPre=-/usr/local/bin/screenctl wake$' /etc/systemd/system/buffyboard.service \
  || { echo "::error::buffyboard.service 缺 ExecStartPre screenctl wake"; exit 1; }
# --- 首次启动扩容：只对根分区 resize2fs，绝不重新分区 ---
# sm7150 分区表是高通整盘布局，根分区 /dev/sda32 的边界绝对不能动；
# rootfs 镜像做成 5G，刷入后文件系统仍是 5G，这里只把文件系统撑满分区。
cat > /usr/local/sbin/grow-rootfs.sh <<'GROW'
#!/bin/bash
LOCK=/var/.resize-done
[ -f "$LOCK" ] && exit 0
ROOT_DEV=$(findmnt -n -o SOURCE /)
[ -n "$ROOT_DEV" ] || exit 0
case "$ROOT_DEV" in /dev/*) ;; *) exit 0 ;; esac
# 只扩文件系统；严禁 parted / fdisk / sgdisk，分区表一律不动
resize2fs "$ROOT_DEV" >/var/log/grow-rootfs.log 2>&1 && touch "$LOCK"
exit 0
GROW
chmod +x /usr/local/sbin/grow-rootfs.sh
cat > /etc/systemd/system/grow-rootfs.service <<'GSVC'
[Unit]
Description=One-time rootfs grow (resize2fs only, no repartition)
After=local-fs.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/grow-rootfs.sh
[Install]
WantedBy=multi-user.target
GSVC
systemctl enable grow-rootfs.service

# --- 虚拟键盘：uinput 开机加载 + kb-toggle 自启 ---
echo uinput > /etc/modules-load.d/uinput.conf
systemctl enable systemd-modules-load.service 2>/dev/null || true
systemctl enable kb-toggle.service

# --- fastfetch（root + $USER_NAME）---
cp /tmp/fastfetch/fastfetch /usr/bin/fastfetch
chmod 755 /usr/bin/fastfetch
for home in /root "/home/$USER_NAME"; do
  [ -d "$home" ] || continue
  mkdir -p "$home/.config/fastfetch/ascii"
  cp /tmp/fastfetch/config.jsonc "$home/.config/fastfetch/config.jsonc"
  cp /tmp/fastfetch/ascii/ascii_1.txt "$home/.config/fastfetch/ascii/ascii_1.txt"
  chown -R root:root "$home/.config/fastfetch"
done
# 只在交互式 bash 输出一次 fastfetch：login shell 会先读 /etc/profile 再读
# /etc/bash.bashrc，两处都写会导致开机/新开终端输出两次。
# 排除 ttyGS0（COM15 串口）：PC 没读串口时 fastfetch 会卡在 tty write 写不完，
# 既阻塞串口 shell 又拖慢 serial-getty 停止（曾导致关机多等 15s）。
sed -i '/fastfetch/d' /etc/profile /etc/bash.bashrc 2>/dev/null || true
echo '[ -x /usr/bin/fastfetch ] && [ -t 0 ] && [ "$(tty 2>/dev/null)" != /dev/ttyGS0 ] && fastfetch' >> /etc/bash.bashrc
echo "Ubuntu Server for Redmi K20 (sm7150)" > /etc/motd

# 静默 console（ADSP crash 刷屏）+ mi5s 字号（VGA 16x32）的 service
# 由 sm7150/overlay 在 chroot 外铺入，chroot 内只负责 enable（见 runner 侧）。

echo "=========== 清除 snap / cloud-init ==========="
apt-get purge -y snapd cloud-init 2>/dev/null || true
rm -rf /snap /var/lib/snapd /var/cache/snapd /var/lib/cloud /etc/cloud
rm -f /usr/bin/snap /snap/bin/snap 2>/dev/null || true

echo "=========== 断言 ==========="
for f in /usr/bin/bootmac /usr/bin/rz /usr/bin/sz /usr/bin/dtc /usr/bin/docker /usr/local/bin/docker-compose /usr/bin/hciconfig /usr/bin/lspci /lib/systemd/system/bootmac-bluetooth.service /etc/systemd/system/bluetooth.target.wants/bootmac-bluetooth.service /lib/modules/"$KVER" /boot/initrd.img-"$KVER" /usr/sbin/init; do
  [ -e "$f" ] || { echo "missing $f"; exit 1; }
done
for p in util-linux-extra wget docker-ce; do
  dpkg -s "$p" >/dev/null 2>&1 || { echo "::error::缺包 $p"; exit 1; }
done
getent group docker >/dev/null || { echo "::error::docker 组不存在"; exit 1; }
id -nG "$USER_NAME" | grep -qw docker || { echo "::error::$USER_NAME 未加入 docker 组"; exit 1; }
[ -x /usr/local/bin/docker-compose ] && [ "$(stat -c%s /usr/local/bin/docker-compose)" -gt 10000000 ] \
  || { echo "::error::docker-compose 不可执行或文件异常"; exit 1; }
# 收尾配置断言：必须是「非空且可执行」，只查 -e 曾放过 0 字节文件（img2simg 抢写导致）
for f in /etc/motd \
         /usr/local/sbin/grow-rootfs.sh /etc/systemd/system/grow-rootfs.service \
         /etc/modules-load.d/uinput.conf /etc/modules-load.d/qcom-wdt.conf \
         /etc/systemd/system/quiet-console.service \
         /etc/systemd/system/console-font.service \
         /etc/systemd/system/fb-restore.service \
         /etc/systemd/system/kmsg-console.service \
         /etc/systemd/system/ttygs0-shutdown.service \
         /etc/systemd/system/screen-idle.service \
         /etc/systemd/journald.conf.d/10-console.conf \
         /etc/systemd/system/systemd-journal-flush.service.d/10-short-timeout.conf \
         /etc/systemd/system/rmtfs.service.d/10-short-stop.conf \
         /usr/local/sbin/kmsg-console.sh \
         /etc/default/console-setup \
         /usr/share/consolefonts/Lat15-VGA32x16.psf.gz \
         /etc/profile.d/zz-console-locale.sh \
         /usr/local/src/kb-toggle.c /usr/local/src/fb-restore.c /usr/local/src/screen-idle.c \
         /usr/local/src/serial-tcsetattr-now.c /usr/local/src/kmsg-console.c \
         /usr/local/bin/kmsg-console \
         /etc/sysctl.d/99-quiet-console.conf \
         /etc/chrony/chrony.conf /etc/console-keys.kmap /etc/systemd/system/console-keys.service \
         /etc/systemd/logind.conf.d/10-powerkey.conf \
         /etc/udev/rules.d/10-wlan-mac.rules /usr/local/sbin/wlan-mac.sh \
         /usr/local/sbin/reboot; do
  [ -s "$f" ] || { echo "::error::收尾配置缺失或为空 $f"; exit 1; }
done
[ "$(stat -c%s /usr/share/consolefonts/Lat15-VGA32x16.psf.gz)" -gt 4000 ] \
  || { echo "::error::控制台字体缺 Braille 扩展"; exit 1; }
for f in /usr/bin/fastfetch /usr/local/bin/kb-toggle /usr/local/bin/fb-restore /usr/local/bin/screen-idle /usr/bin/buffyboard /usr/local/sbin/grow-rootfs.sh \
         /usr/local/sbin/fb-boot-console.sh /usr/local/sbin/wlan-mac.sh /usr/local/bin/screenctl /usr/local/sbin/console-keys /usr/local/sbin/reboot; do
  [ -x "$f" ] && [ -s "$f" ] || { echo "::error::收尾配置不可执行或为空 $f"; exit 1; }
done
[ "$(stat -c%s /usr/bin/fastfetch)" -gt 100000 ] || { echo "::error::fastfetch 大小异常"; exit 1; }
for home in /root "/home/$USER_NAME"; do
  [ -s "$home/.config/fastfetch/config.jsonc" ] || { echo "::error::缺 fastfetch config ($home)"; exit 1; }
  [ -s "$home/.config/fastfetch/ascii/ascii_1.txt" ] || { echo "::error::ascii_1.txt 为空 ($home)"; exit 1; }
  grep -q '"type": "file"' "$home/.config/fastfetch/config.jsonc" \
    || { echo "::error::fastfetch config 未启用 ASCII 图 ($home)"; exit 1; }
  grep -q '"key": "Model' "$home/.config/fastfetch/config.jsonc" \
    || { echo "::error::fastfetch config 缺 Model 行 ($home)"; exit 1; }
  grep -q '"key": "GPU' "$home/.config/fastfetch/config.jsonc" \
    || { echo "::error::fastfetch config 缺 GPU 模块 ($home)"; exit 1; }
  grep -q '"key": "WiFi' "$home/.config/fastfetch/config.jsonc" \
    || { echo "::error::fastfetch config 缺 WiFi 模块 ($home)"; exit 1; }
done
! grep -q fastfetch /etc/profile || { echo "::error::/etc/profile 仍有 fastfetch（会重复输出）"; exit 1; }
grep -q 'fastfetch' /etc/bash.bashrc || { echo "::error::/etc/bash.bashrc 未加 fastfetch"; exit 1; }
[ "$(grep -c fastfetch /etc/bash.bashrc)" -eq 1 ] || { echo "::error::fastfetch 调用超过一次"; exit 1; }
grep -q 'ttyGS0' /etc/bash.bashrc || { echo "::error::fastfetch 未排除 ttyGS0 串口（满缓冲会阻塞串口 shell/关机）"; exit 1; }
# ttyGS0 串口壳必须是直接 bash（不能退回 agetty --autologin + login，否则关机被串口阻塞拖 30~90s）
if [ "$SERIES_READLINE" = 1 ]; then
  grep -q '^ExecStart=/bin/bash -i$' /etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf \
    || { echo "::error::serial-getty@ttyGS0 未改为直接 bash -i"; exit 1; }
  grep -q '^Environment=TERM=xterm$' /etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf \
    || { echo "::error::serial-getty@ttyGS0 缺 TERM=xterm"; exit 1; }
  grep -q '^Environment=INPUTRC=/etc/inputrc.serial$' /etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf \
    || { echo "::error::serial-getty@ttyGS0 缺 INPUTRC=/etc/inputrc.serial"; exit 1; }
  grep -q '^Environment=LD_PRELOAD=/usr/local/lib/libserial-tcsetattr-now.so$' /etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf \
    || { echo "::error::serial-getty@ttyGS0 缺 LD_PRELOAD tcsetattr 垫片（readline 退出会卡死关机）"; exit 1; }
  [ -s /etc/inputrc.serial ] && [ -s /usr/local/lib/libserial-tcsetattr-now.so ] \
    || { echo "::error::串口 readline 配置或垫片为空"; exit 1; }
else
  grep -q '^ExecStart=/bin/bash --noediting -i$' /etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf \
    || { echo "::error::6.18 串口壳应保留 --noediting bash"; exit 1; }
fi
grep -q '^ForwardToConsole=no$' /etc/systemd/journald.conf.d/10-console.conf \
  || { echo "::error::journald 仍向 ttyGS0 转发日志（插 USB 不读会卡开机）"; exit 1; }
[ -x /usr/local/bin/kmsg-console ] \
  || { echo "::error::缺非阻塞 kmsg-console"; exit 1; }
grep -q '^TimeoutStopSec=3$' /etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf \
  || { echo "::error::serial-getty@ttyGS0 缺 TimeoutStopSec=3 兜底"; exit 1; }
[ -L /etc/systemd/system/multi-user.target.wants/screen-idle.service ] \
  || { echo "::error::screen-idle.service 未 enable"; exit 1; }
# 固件断言：/lib/firmware 与 /usr/share/qcom 两条路径都要铺进去（缺一则构建失败）
for f in /lib/firmware/qcom/sm7150/xiaomi/davinci/adsp.mbn \
         /lib/firmware/ath10k/WCN3990/hw1.0/board-2.bin.zst \
         /lib/firmware/qca/crbtfw21.tlv.zst \
         /usr/share/qcom/sm7150/Xiaomi/davinci/sensors/sns_reg.conf; do
  [ -e "$f" ] || { echo "::error::固件缺失 $f"; exit 1; }
done
# build 软链必须指向 headers 路径，不能是构建机路径（否则刷机后编译外部模块失败）
[ "$(readlink /lib/modules/"$KVER"/build)" = "/usr/src/linux-headers-$KVER" ] \
  || { echo "::error::build 软链未指向 /usr/src/linux-headers-$KVER: $(readlink /lib/modules/$KVER/build)"; exit 1; }
for p in snapd cloud-init; do
  if dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed"; then
    echo "::error::$p is still installed"; exit 1
  fi
done
if command -v snap >/dev/null 2>&1 || [ -d /snap ]; then
  echo "::error::snap is still present"; exit 1
fi

apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
echo "=========== done ==========="
