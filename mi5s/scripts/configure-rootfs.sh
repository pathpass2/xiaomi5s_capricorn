#!/bin/bash
# 在 chroot 内执行的 rootfs 配置脚本（Ubuntu 22.04 arm64）。
set -euo pipefail

USERNAME="${USERNAME:-pathpass2}"
USER_PASSWORD="${USER_PASSWORD:-1234}"
LOCALE="${LOCALE:-zh_CN.UTF-8}"
EXTRA_LOCALE="${EXTRA_LOCALE:-en_US.UTF-8}"
TIMEZONE="${TIMEZONE:-Asia/Shanghai}"
APT_MIRROR="${APT_MIRROR:-mirrors.ustc.edu.cn}"

export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

trap 'echo "configure-rootfs.sh: 第 $LINENO 行失败" >&2' ERR

# ---------------------------------------------------------------------------
# 强制配置源和 DNS（必须在 apt-get update 之前）
# ---------------------------------------------------------------------------
echo "=============== 强制配置源和 DNS ==============="

# 写入强制覆盖的源（使用 http 防止 UB Base 缺少 ca-certificates 报错）
cat > /etc/apt/sources.list <<EOF
deb http://${APT_MIRROR}/ubuntu-ports/ ${SUITE:-jammy} main restricted universe multiverse
deb http://${APT_MIRROR}/ubuntu-ports/ ${SUITE:-jammy}-updates main restricted universe multiverse
deb http://${APT_MIRROR}/ubuntu-ports/ ${SUITE:-jammy}-backports main restricted universe multiverse
deb http://${APT_MIRROR}/ubuntu-ports/ ${SUITE:-jammy}-security main restricted universe multiverse
EOF

# 强制覆盖 DNS，解决可能存在的解析失败问题
rm -f /etc/resolv.conf
cat > /etc/resolv.conf <<EOF
nameserver 223.5.5.5
nameserver 119.29.29.29
EOF

# ---------------------------------------------------------------------------
# 禁用 snap 和 cloud-init 网络管理
# ---------------------------------------------------------------------------
echo "=============== 屏蔽 Snap 和 Netplan ==============="
# 阻止 apt 安装 snapd 以及将其作为依赖
cat > /etc/apt/preferences.d/nosnap.pref <<'SNAPCONF'
Package: snapd
Pin: release a=*
Pin-Priority: -10
SNAPCONF

# 标记 Netplan 和 Cloud-init 为 hold，防止其接管网络
apt-mark hold netplan.io cloud-init 2>/dev/null || true

# ---------------------------------------------------------------------------
# 小工具
# ---------------------------------------------------------------------------
require_file() {
    if [ ! -f "$1" ]; then
        echo "缺少 $1 —— 检查 overlay/ 是否完整以及 workflow 的拷贝顺序" >&2
        exit 1
    fi
}

sed_assert() {
    local pattern="$1" file="$2" expect="$3"
    require_file "$file"
    sed -i -E "$pattern" "$file"
    if ! grep -qF -- "$expect" "$file"; then
        echo "改写 $file 失败：预期出现 '$expect'，实际内容：" >&2
        cat "$file" >&2
        exit 1
    fi
}

# ---------------------------------------------------------------------------
echo "=============== 安装软件包 ==============="
# ---------------------------------------------------------------------------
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
apt_update_retry
apt_install_retry \
    locales \
    console-setup kbd fonts-dejavu \
    sudo vim git vsftpd nano less wget util-linux-extra \
    curl lrzsz psmisc ca-certificates \
    openssh-server openssh-client \
    net-tools ethtool ifupdown iputils-ping \
    network-manager wpasupplicant wireless-regdb rfkill iw \
    bluez bluez-tools bluetooth pciutils \
    libpam-systemd zip unzip bzip2 \
    chrony device-tree-compiler \
    htop kmod usbutils i2c-tools fdisk \
    make gcc libc6-dev zram-tools git \
    libevdev2 libinput10 libxkbcommon0 \
    initramfs-tools busybox \
    ncurses-term \
    libinih1 \
    language-pack-zh-hans \
    apt-transport-https software-properties-common

# ---------------------------------------------------------------------------
echo "=============== 安装 Docker ==============="
# ---------------------------------------------------------------------------
# 卸载可能存在的旧版本
apt-get remove -y docker docker-engine docker-ce docker.io containerd runc || true

# 添加阿里云 Docker 源和 GPG 密钥
curl -fsSL https://mirrors.ustc.edu.cn/docker-ce/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/trusted.gpg.d/docker.gpg
echo "deb [arch=arm64] https://mirrors.ustc.edu.cn/docker-ce/linux/ubuntu noble stable" > /etc/apt/sources.list.d/docker.list

# 更新源并安装 Docker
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

# ---------------------------------------------------------------------------
echo "=============== locale ==============="
# ---------------------------------------------------------------------------
enable_locale() {
    local loc="$1" esc
    esc=$(printf '%s' "$loc" | sed 's/[.[\*^$]/\\&/g')
    sed -i -E "s/^# *(${esc}[[:space:]]+[^[:space:]]+)/\1/" /etc/locale.gen
    grep -qE "^${esc}[[:space:]]" /etc/locale.gen || echo "${loc} UTF-8" >> /etc/locale.gen
}
enable_locale "$LOCALE"
[ -n "$EXTRA_LOCALE" ] && enable_locale "$EXTRA_LOCALE"
locale-gen

# 默认中文。LC_TIME 跟随 LANG，zh_CN.UTF-8 下时间格式本身就是 24 小时制（%H:%M）。
update-locale LANG="$LOCALE" LC_TIME="$LOCALE"

# ---------------------------------------------------------------------------
echo "=============== 控制台字体 ==============="
# ---------------------------------------------------------------------------
require_file /etc/default/console-setup
setupcon --save-only || echo "setupcon 在 chroot 内失败属正常，配置已落盘"

# ---------------------------------------------------------------------------
echo "=============== 用户 ==============="
# ---------------------------------------------------------------------------
if ! id "$USERNAME" >/dev/null 2>&1; then
    useradd -m -s /bin/bash "$USERNAME"
fi
echo "${USERNAME}:1234" | chpasswd
echo "root:1234" | chpasswd

# 加入 sudo 组
for g in sudo video input audio dialout plugdev docker; do
    if getent group "$g" >/dev/null; then
        usermod -aG "$g" "$USERNAME"
    else
        echo "跳过不存在的组：$g"
    fi
done

# 设置 sudo 免密
echo "${USERNAME} ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/${USERNAME}"
chmod 440 "/etc/sudoers.d/${USERNAME}"

# ---------------------------------------------------------------------------
echo "=============== 用户名同步到 unit 文件 ==============="
# ---------------------------------------------------------------------------
sed_assert "s/--autologin [^ ]+/--autologin ${USERNAME}/" \
    /etc/systemd/system/getty@tty1.service.d/override.conf \
    "--autologin ${USERNAME}"

sed_assert "s/--autologin [^ ]+/--autologin ${USERNAME}/" \
    "/etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf" \
    "--autologin ${USERNAME}"

# ---------------------------------------------------------------------------
echo "=============== SSH ==============="
# ---------------------------------------------------------------------------
install -d -m 700 -o "$USERNAME" -g "$USERNAME" "/home/${USERNAME}/.ssh"
install -m 600 -o "$USERNAME" -g "$USERNAME" /dev/null "/home/${USERNAME}/.ssh/authorized_keys"

install -d /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-local.conf <<'SSHCONF'
PasswordAuthentication yes
PermitRootLogin yes
SSHCONF

# ---------------------------------------------------------------------------
echo "=============== 主机名 ==============="
# ---------------------------------------------------------------------------
echo "xiaomi5s" > /etc/hostname
grep -q "127.0.1.1" /etc/hosts || echo "127.0.1.1 ${USERNAME} xiaomi5s" >> /etc/hosts

# ---------------------------------------------------------------------------
echo "=============== 时区 ==============="
# ---------------------------------------------------------------------------
# 时区 + 阿里云 NTP：chrony 替换 systemd-timesyncd，开机联网后自动校准（makestep 立即纠正偏差）
ln -sf "/usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
echo "${TIMEZONE}" > /etc/timezone
mkdir -p /etc/chrony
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

# ---------------------------------------------------------------------------
echo "=============== 网络与 USB 网卡配置 ==============="
# ---------------------------------------------------------------------------
# 1. 强制 NetworkManager 管理所有设备，防止 USB 网卡被识别为 unmanaged
mkdir -p /etc/NetworkManager/conf.d/
cat > /etc/NetworkManager/conf.d/10-globally-managed-devices.conf <<'NMCONF'
[keyfile]
unmanaged-devices=none
NMCONF

# 2. 为所有有线以太网卡（eth* 或 enx* 即 USB 网卡）开启 DHCP 自动连接
mkdir -p /etc/NetworkManager/system-connections/
cat > /etc/NetworkManager/system-connections/default-wired.nmconnection <<'NMCONN'
[connection]
id=default-wired
uuid=7a9b1e2c-3d4f-5a6b-7c8d-9e0f1a2b3c4d
type=ethernet
autoconnect=true
autoconnect-priority=10

[ethernet]
mac-address-blacklist=

[ipv4]
method=auto

[ipv6]
addr-gen-mode=stable-privacy
method=auto
NMCONN

# 3. 确保该配置文件的权限正确（NetworkManager 要求 600）
chmod 600 /etc/NetworkManager/system-connections/default-wired.nmconnection

# ---------------------------------------------------------------------------
echo "=============== 脚本权限 ==============="
# ---------------------------------------------------------------------------
for f in /usr/bin/power.sh /usr/bin/hkdm /usr/bin/buffyboard /usr/local/sbin/grow-rootfs; do
    if [ -e "$f" ]; then
        chmod 755 "$f"
    else
        echo "警告：$f 不存在" >&2
    fi
done
# 电源键守护：源码随 overlay 铺入 /usr/local/src/power-key.c，在 chroot 内编译
if [ -f /usr/local/src/power-key.c ]; then
    gcc -O2 -Wall -o /usr/local/bin/power-key /usr/local/src/power-key.c
    chmod 755 /usr/local/bin/power-key
fi
# 屏幕亮着且 30 秒无本地输入（按键/触摸/虚拟键盘 uinput）自动息屏，复用 screenctl off
if [ -f /usr/local/src/screen-idle.c ]; then
    gcc -O2 -Wall -o /usr/local/bin/screen-idle /usr/local/src/screen-idle.c
    chmod 755 /usr/local/bin/screen-idle
    cat > /etc/systemd/system/screen-idle.service <<'SIDLE'
[Unit]
Description=Auto blank screen after 30s of no local input
# 不能写 After=multi-user.target：本单元 WantedBy=multi-user.target，会变成
# 等所有 multi-user 单元起完才启动；而 multi-user 还会被 serial-getty@ttyGS0
# 等设备超时（未插 USB 时 80 秒）拖住，导致开机后近两分钟才息屏。
# 也不能用 ConditionPathExists=/dev/fb0：显示驱动在开机 ~14s 才注册 fb0，
# 早于该时间的启动会被条件直接跳过且不再重试（实测息屏完全失效）。
# 改为 ExecStartPre 等待 fb0 出现（最多 120s）。
After=systemd-user-sessions.service console-keys.service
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
fi
[ -d /etc/hkdm ] && chmod -R a+rX /etc/hkdm

# ---------------------------------------------------------------------------
echo "=============== systemd 服务 ==============="
# ---------------------------------------------------------------------------
systemctl enable ssh
systemctl enable NetworkManager
systemctl disable systemd-timesyncd 2>/dev/null || true
systemctl enable chrony
systemctl enable getty@tty1.service
systemctl enable serial-getty@ttyGS0.service
systemctl enable docker

require_file /usr/local/sbin/grow-rootfs
systemctl enable grow-rootfs.service

# zram
systemctl enable zramswap

chown root:root /etc/hkdm
chown root:root /etc/hkdm/config.d
chown root:root /etc/hkdm/config.d/power.toml
chmod 755 /etc/hkdm
chmod 755 /etc/hkdm/config.d
chmod 644 /etc/hkdm/config.d/power.toml

chmod 755 /usr/local/bin/*
chmod 755 /usr/local/libexec/*
chmod 755 /usr/local/sbin/*

systemctl enable console-keys.service
[ -x /usr/local/bin/power-key ] && systemctl enable power-key.service

if [ -x /usr/bin/hkdm ]; then
    systemctl enable hkdm.service
else
    echo "警告：/usr/bin/hkdm 不存在，跳过 hkdm.service" >&2
fi

# ---------------------------------------------------------------------------
echo "=============== initramfs ==============="
# ---------------------------------------------------------------------------
update-initramfs -u || echo "update-initramfs 失败（无内核时属正常）"

# ---------------------------------------------------------------------------
echo "=============== 清理 ==============="
# ---------------------------------------------------------------------------
# hciconfig(bluez) / lspci(pciutils) 必须可用
command -v hciconfig >/dev/null && command -v lspci >/dev/null \
  || { echo "::error::hciconfig 或 lspci 缺失（bluez / pciutils）"; exit 1; }

for p in util-linux-extra wget docker-ce; do
    dpkg -s "$p" >/dev/null 2>&1 || { echo "::error::缺包 $p"; exit 1; }
done
getent group docker >/dev/null || { echo "::error::docker 组不存在"; exit 1; }
id -nG "$USERNAME" | grep -qw docker || { echo "::error::$USERNAME 未加入 docker 组"; exit 1; }
[ -x /usr/local/bin/docker-compose ] && [ "$(stat -c%s /usr/local/bin/docker-compose)" -gt 10000000 ] \
    || { echo "::error::docker-compose 不可执行或文件异常"; exit 1; }

apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

echo 'Ubuntu 22.04 ARM64 base rootfs' > /etc/motd
echo "=============== 完成 ==============="
