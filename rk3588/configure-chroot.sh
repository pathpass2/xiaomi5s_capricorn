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
cat > /etc/apt/preferences.d/nosnap.pref <<'PREF'
Package: snapd
Pin: release a=*
Pin-Priority: -10
PREF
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
  chrony htop fdisk util-linux-extra \
  lrzsz device-tree-compiler \
  libpam-systemd zip unzip bzip2 busybox ncurses-term \
  libinih1 language-pack-zh-hans apt-transport-https software-properties-common \
  libevdev2 libinput10 libxkbcommon0 \
  cloud-guest-utils \
  build-essential git pkg-config libudev-dev

echo "=========== 控制台字体（VGA 16x32 + Braille 盲文点阵）==========="
# console-setup 自带 Lat15-VGA32x16 没有 Braille (U+2800-28FF) 字形，
# tty1/HDMI 控制台上 fastfetch 的盲文 ASCII 图会显示为乱码（SSH 正常）。
# 覆盖同名文件为追加了 256 个 Braille 字形的版本；同时让 console-font.service 在开机时
# 强制重设字体，避免 udev/DRM 探测顺序导致字体未应用。
mkdir -p /usr/share/consolefonts
cp -f /tmp/consolefonts/Lat15-VGA32x16.psf.gz /usr/share/consolefonts/Lat15-VGA32x16.psf.gz
[ "$(stat -c%s /usr/share/consolefonts/Lat15-VGA32x16.psf.gz)" -gt 4000 ] \
  || { echo "::error::含 Braille 的 Lat15-VGA32x16.psf.gz 未铺入（大小异常）"; exit 1; }
cat > /etc/default/console-setup <<'CONSOLESETUP'
ACTIVE_CONSOLES="/dev/tty[1-6]"
CHARMAP="UTF-8"
CODESET="Lat15"
FONTFACE="VGA"
FONTSIZE="16x32"
VIDEOMODE=
CONSOLESETUP
cat > /etc/systemd/system/console-font.service <<'CFSVC'
[Unit]
Description=Apply VGA 16x32 console font with Braille glyphs
After=systemd-vconsole-setup.service console-setup.service
ConditionPathExists=/etc/default/console-setup

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'command -v setupcon >/dev/null 2>&1 && setupcon --force --font-only || true'

[Install]
WantedBy=multi-user.target
CFSVC

echo "=========== 控制台 locale（tty1-6 用 C.UTF-8，避免 nmcli/ifconfig 中文缺字乱码）==========="
mkdir -p /etc/profile.d
cat > /etc/profile.d/zz-console-locale.sh <<'CLOC'
# tty1-6 物理控制台统一用 C.UTF-8：避免 ifconfig/nmcli 等输出中文在
# VGA 16x32 控制台字体里缺字变成乱码/问号；SSH/pts 会话仍保留
# /etc/default/locale 里的中文（zh_CN.UTF-8）。
case "$(tty 2>/dev/null)" in
  /dev/tty[1-6])
    export LANG=C.UTF-8
    export LC_ALL=C.UTF-8
    ;;
esac
CLOC
chmod 644 /etc/profile.d/zz-console-locale.sh

echo "=========== Docker（同 mi5s：ustc docker-ce 源，失败回退官方源）==========="
apt-get remove -y docker docker-engine docker-ce docker.io containerd runc || true
DOCKER_REPO="https://mirrors.ustc.edu.cn/docker-ce/linux/ubuntu"
if ! curl -fsSL --retry 3 --connect-timeout 20 "$DOCKER_REPO/gpg" -o /tmp/docker.gpg; then
  echo "::warning::ustc docker-ce 源不可达，回退 download.docker.com"
  DOCKER_REPO="https://download.docker.com/linux/ubuntu"
  curl -fsSL --retry 5 --connect-timeout 20 "$DOCKER_REPO/gpg" -o /tmp/docker.gpg
fi
gpg --dearmor -o /etc/apt/trusted.gpg.d/docker.gpg < /tmp/docker.gpg
rm -f /tmp/docker.gpg
echo "deb [arch=arm64] $DOCKER_REPO noble stable" > /etc/apt/sources.list.d/docker.list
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

echo "=========== 内核 deb 包（小米5s 方法：dpkg 安装 headers/image/libc-dev）==========="
# 顺序参考 mi5s：先 libc-dev，再 image，最后 headers
dpkg -i /tmp/debs/linux-libc-dev-*.deb 2>/dev/null || true
dpkg -i /tmp/debs/linux-image-*.deb 2>/dev/null || true
dpkg --configure -a || true
dpkg -i /tmp/debs/linux-headers-*.deb 2>/dev/null || true
dpkg --configure -a || true
ls -l /usr/src/ 2>/dev/null || true

echo "=========== 内核模块 / 固件 ==========="
cp -a /tmp/modules/lib/modules/. /lib/modules/
# 拷贝来自 runner（uid 1001），统一改回 root:root，避免 /lib/modules 下出现 1001 属主
chown -R root:root /lib/modules
# build 软链修正：确保指向 headers 路径而非构建机路径（双保险，源头已改一次）
rm -rf "/lib/modules/$KVER/build"
ln -s "/usr/src/linux-headers-$KVER" "/lib/modules/$KVER/build"
# 固件唯一来源：仓库 rk3588/firmware（正常工作的 Fedora 3588 rootfs 提取的完整 /lib/firmware）
# 含 AP6275P brcm/brcmfmac43752-pcie.{bin,txt,clm_blob}、ap6275p/BCM4362A2.hcd、
# arm/mali/arch10.8/mali_csffw.bin 等；缺失直接失败，不再下载任何固件包。
test -d /tmp/firmware || { echo "::error::/tmp/firmware missing (repo firmware not staged)"; exit 1; }
cp -a /tmp/firmware/. /lib/firmware/
chown -R root:root /lib/firmware

echo "=========== /sbin/init 软链（缺失会导致内核 panic 黑屏）==========="
mkdir -p /usr/sbin
ln -sfn /usr/lib/systemd/systemd /usr/sbin/init
test -e /sbin/init || { echo "::error::/sbin/init 软链创建失败"; exit 1; }

echo "=========== 裁剪 firmware / 文档（保留全部驱动模块）==========="
# 固件全部来自仓库 rk3588/firmware；仅删除与 RK3588 无关的厂商大目录控制 rootfs 体积。
# 模块体积由 INSTALL_MOD_STRIP=1 去 debug 解决；不使用 xz 压缩（要求保留 .ko 明文）。
# 不再删除 drivers/accel、drivers/gpu/drm/rockchip、sound/soc/rockchip、drivers/media：
# 之前删掉后 rocket(NPU) 模块完全缺失、rockchipdrm 只能靠旧 initrd 里的副本撑显示。
rm -rf /usr/share/doc /usr/share/man /usr/share/info
find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'zh_CN' ! -name 'en_US' -exec rm -rf {} + 2>/dev/null || true
cd /lib/firmware
for d in intel radeon amdgpu qcom mediatek qca atheros mrvl msm freescale ti qlogic; do
  rm -rf "$d" 2>/dev/null || true
done
depmod -a "$KVER" || true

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

echo "=========== 网络 / 时区 ==========="
echo "rk3588" > /etc/hostname
grep -q "127.0.1.1" /etc/hosts || echo "127.0.1.1 rk3588" >> /etc/hosts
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

echo "=========== 禁用 systemd-repart（否则会自动建第三个分区打乱 uboot）==========="
for f in /lib/systemd/system/systemd-repart.service \
         /lib/systemd/system/systemd-repart@.service \
         /usr/lib/systemd/system/systemd-repart.service; do
  [ -e "$f" ] && mv "$f" "$f.bak" && echo "disabled $f"
done
systemctl disable systemd-repart.service 2>/dev/null || true

echo "=========== /etc/fstab（boot + rootfs 按 UUID 挂载）==========="
if [ "${BOOT_LAYOUT:-disk}" = "update" ]; then
  # update.img 布局：分区 1 uboot / 分区 2 boot(Android boot.img, 非 ext4) / 分区 3 rootfs
  # boot 分区是 Android boot image，不能按 ext4 挂载；内核 cmdline 来自 dts chosen bootargs
  # (root=/dev/mmcblk0p3)，fstab 只保留根分区（按 UUID）。
  cat > /etc/fstab <<FSTAB
UUID=$ROOT_UUID / ext4 defaults,noatime 0 1
FSTAB
else
  cat > /etc/fstab <<FSTAB
UUID=$ROOT_UUID / ext4 defaults,noatime 0 1
UUID=$BOOT_UUID /boot ext4 defaults,noatime 0 2
FSTAB
fi

echo "=========== 首次启动扩容 rootfs（分区 2）==========="
cat > /usr/local/sbin/grow-rootfs.sh <<'GROW'
#!/bin/bash
LOCKFILE="/var/.resize-done"
[ -f "$LOCKFILE" ] && exit 0
ROOT_DEV=$(findmnt -n -o SOURCE /)
MMC_DEV=$(lsblk -no PKNAME "$ROOT_DEV" 2>/dev/null)
[ -n "$MMC_DEV" ] || exit 0
case "$MMC_DEV" in mmcblk*|sd*|nvme*) ;; *) exit 0 ;; esac
PART=$(cat "/sys/class/block/$(basename "$ROOT_DEV")/partition" 2>/dev/null)
[ -n "$PART" ] || exit 0
# 用 cloud-guest-utils 自带的 growpart（原来调用未安装的 parted，导致扩容从未执行）
growpart "/dev/$MMC_DEV" "$PART" || true
resize2fs "$ROOT_DEV" || exit 0
touch "$LOCKFILE"
exit 0
GROW
chmod +x /usr/local/sbin/grow-rootfs.sh
cat > /etc/systemd/system/grow-rootfs.service <<'GSVC'
[Unit]
Description=One-time rootfs partition resize
After=local-fs.target
ConditionPathExists=/usr/local/sbin/grow-rootfs.sh
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/grow-rootfs.sh
[Install]
WantedBy=multi-user.target
GSVC

echo "=========== 开机自启 ==========="
systemctl disable systemd-timesyncd 2>/dev/null || true
systemctl enable ssh NetworkManager chrony bluetooth.service grow-rootfs.service console-font.service
for s in bootmac@bluetooth.service; do
  systemctl enable "$s" 2>/dev/null || true
done
mkdir -p /etc/systemd/system-preset
cat > /etc/systemd/system-preset/00-local-enable.preset <<'PRESET'
enable bluetooth.service
PRESET

echo "=========== initramfs（boot 分区要用；和参考 workflow 一致）==========="
# update_initramfs=no：后续 apt 安装不再自动重建 initramfs（避免 chroot 里
# 环境不一致时把 initramfs 搞坏——参考 workflow 同款）
sed -i 's/^update_initramfs=.*/update_initramfs=no/' /etc/initramfs-tools/update-initramfs.conf 2>/dev/null || true
sed -i 's/^COMPRESS=.*/COMPRESS=gzip/' /etc/initramfs-tools/initramfs.conf 2>/dev/null || true
# 同 boot uInitrd：root 存储(sdhci/dwmmc/mmc_block)与 ext4 都是编进内核的，
# MODULES=list + 空模块列表即可，initrd 从 ~180M 降到 <40M
sed -i 's/^MODULES=.*/MODULES=list/' /etc/initramfs-tools/initramfs.conf 2>/dev/null || true
echo "# root storage (mmc/sdhci) and ext4 are built-in; no modules needed in initrd" > /etc/initramfs-tools/modules
locale-gen en_US.UTF-8 2>/dev/null || true
update-initramfs -c -k "$KVER"
INITRD_SZ=$(stat -c%s "/boot/initrd.img-$KVER")
echo "rootfs initrd.img size: $INITRD_SZ bytes"
[ "$INITRD_SZ" -lt 41943040 ] || { echo "::error::rootfs initrd >= 40MiB"; exit 1; }

echo "=========== 清除 snap / cloud-init ==========="
apt-get purge -y snapd cloud-init 2>/dev/null || true
rm -rf /snap /var/lib/snapd /var/cache/snapd /var/lib/cloud /etc/cloud
rm -f /usr/bin/snap /snap/bin/snap 2>/dev/null || true

echo "=========== fastfetch（root + pathpass2 账户）==========="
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
sed -i '/fastfetch/d' /etc/profile /etc/bash.bashrc 2>/dev/null || true
echo '[ -x /usr/bin/fastfetch ] && [ -t 0 ] && fastfetch' >> /etc/bash.bashrc

echo "=========== adbd（TypeC 连电脑 adb 控制）==========="
# 用 Ubuntu 自带 adbd 包：它自带 /usr/lib/systemd/system/adbd.service 与
# adbd-usb-gadget（configfs + FunctionFS 建 gadget，自动选 UDC fc000000.usb），
# 还自带 modules-load.d/adbd.conf 加载 libcomposite。
# 之前 workflow 自建 /etc/systemd/system/adbd.service 覆盖了它，且 ExecStart
# 指向不存在的 /usr/bin/adbd（实际在 /usr/sbin/adbd -> android-sdk），一直 203/EXEC。
#
# 24.04(noble) 仓库没有 adbd 包（26.04/resolute 才有），下载 resolute 的
# adbd + android 库 deb 解包到 rootfs；其 glibc 要求 <=2.38、libstdc++ <=3.4.32，
# noble(glibc 2.39) 满足。库解到 /usr/lib/aarch64-linux-gnu/android，
# 与 adbd 二进制内 RUNPATH 一致。
if apt_install_retry adbd; then
  echo "adbd installed from $SUITE apt repo"
else
  echo "=========== adbd: $SUITE 无此包，解包 resolute adbd + 依赖库 ==========="
  apt_install_retry libprotobuf32t64 libbrotli1 liblz4-1 libzstd1 libsystemd0 \
    || { echo "::error::adbd runtime libs missing"; exit 1; }
  ADBD_DL=/tmp/adbd-debs
  mkdir -p "$ADBD_DL"
  for rel in \
    "pool/universe/a/android-platform-tools/adbd_34.0.5-12build1_arm64.deb" \
    "pool/universe/a/android-platform-tools/android-libbase_34.0.5-12build1_arm64.deb" \
    "pool/universe/a/android-platform-tools/android-liblog_34.0.5-12build1_arm64.deb" \
    "pool/universe/a/android-platform-tools/android-libcutils_34.0.5-12build1_arm64.deb" \
    "pool/universe/a/android-platform-external-boringssl/android-libboringssl_14.0.0+r45-3_arm64.deb"; do
    f="$ADBD_DL/$(basename "$rel")"
    ok=0
    for base in "https://mirrors.ustc.edu.cn/ubuntu-ports" "http://ports.ubuntu.com/ubuntu-ports"; do
      if curl -fsSL --retry 3 --retry-delay 3 --connect-timeout 20 -o "$f" "$base/$rel"; then ok=1; break; fi
    done
    [ "$ok" = 1 ] || { echo "::error::download failed: $rel"; exit 1; }
    dpkg-deb -x "$f" /
  done
  rm -rf "$ADBD_DL"
fi
test -x /usr/lib/android-sdk/platform-tools/adbd \
  || { echo "::error::adbd binary missing after install"; exit 1; }
test -f /usr/lib/aarch64-linux-gnu/android/libbase.so.0 \
  && test -f /usr/lib/aarch64-linux-gnu/android/libcutils.so.0 \
  && test -f /usr/lib/aarch64-linux-gnu/android/liblog.so.0 \
  && test -f /usr/lib/aarch64-linux-gnu/android/libcrypto.so.0 \
  || { echo "::error::adbd android libs missing"; exit 1; }
test -f /usr/lib/systemd/system/adbd.service \
  || { echo "::error::adbd package unit missing"; exit 1; }
# 去掉对 network-online.target 的等待：没插网线时无需干等，gadget/adb 本身不依赖网络
mkdir -p /etc/systemd/system/adbd.service.d
cat > /etc/systemd/system/adbd.service.d/10-usb.conf <<'ADBD'
[Unit]
Wants=
After=
Wants=sys-kernel-config.mount
After=sys-kernel-config.mount
ADBD
# adbd 包在本段才安装：必须装完再 enable（提前 enable 会报 unit does not exist）
systemctl enable adbd.service

echo "=========== 关闭 swap（zram / swapfile / fstab swap / swap.target）==========="
# 两个 3588 镜像（armbian 整盘 + update.img）都不使用 swap：不装 zram-tools，
# 清理可能存在的 zram/swapfile/fstab swap 行，并 mask swap.target 防开机自动激活
systemctl disable --now zramswap.service swap.target 2>/dev/null || true
systemctl mask swap.target 2>/dev/null || ln -sfn /dev/null /etc/systemd/system/swap.target
systemctl mask zramswap.service zram-tools.service 2>/dev/null || true
if dpkg -s zram-tools >/dev/null 2>&1; then
  apt-get purge -y zram-tools 2>/dev/null || true
fi
rm -f /etc/default/zramswap /etc/default/zramswap.ini /swap.img /swapfile
sed -i -E '/^[^#].*[[:space:]]swap[[:space:]]/d' /etc/fstab 2>/dev/null || true
cat > /etc/sysctl.d/99-disable-swap.conf <<'SYSCTL'
vm.swappiness=0
SYSCTL
# 断言：fstab 无 swap 行、无 swapfile、swap.target/zramswap 已 mask
! grep -qE '^[^#].*[[:space:]]swap[[:space:]]' /etc/fstab \
  || { echo "::error::/etc/fstab still has swap entry"; exit 1; }
[ ! -e /swap.img ] && [ ! -e /swapfile ] \
  || { echo "::error::swapfile still exists"; exit 1; }
[ -L /etc/systemd/system/swap.target ] || { echo "::error::swap.target not masked"; exit 1; }
! dpkg -s zram-tools >/dev/null 2>&1 || { echo "::error::zram-tools still installed"; exit 1; }
echo "swap disabled: zram-tools purged, swap.target/zramswap masked, no swap in fstab"

echo "=========== 断言 ==========="
for f in /lib/modules/"$KVER" /boot/initrd.img-"$KVER" /usr/sbin/init \
         /usr/bin/growpart /usr/bin/rz /usr/bin/sz /usr/bin/dtc /usr/bin/docker \
         /usr/local/bin/docker-compose \
         /usr/bin/hciconfig /usr/bin/lspci \
         /usr/lib/android-sdk/platform-tools/adbd \
         /usr/lib/systemd/system/adbd.service \
         /lib/firmware/brcm/brcmfmac43752-pcie.bin \
         /lib/firmware/brcm/brcmfmac43752-pcie.txt \
         /lib/firmware/brcm/brcmfmac43752-pcie.clm_blob \
         /lib/firmware/arm/mali/arch10.8/mali_csffw.bin \
         /etc/default/console-setup \
         /etc/systemd/system/console-font.service \
         /usr/share/consolefonts/Lat15-VGA32x16.psf.gz \
         /etc/profile.d/zz-console-locale.sh; do
  [ -e "$f" ] || { echo "missing $f"; exit 1; }
done
for p in util-linux-extra wget docker-ce; do
  dpkg -s "$p" >/dev/null 2>&1 || { echo "::error::缺包 $p"; exit 1; }
done
getent group docker >/dev/null || { echo "::error::docker 组不存在"; exit 1; }
id -nG "$USER_NAME" | grep -qw docker || { echo "::error::$USER_NAME 未加入 docker 组"; exit 1; }
[ -x /usr/local/bin/docker-compose ] && [ "$(stat -c%s /usr/local/bin/docker-compose)" -gt 10000000 ] \
  || { echo "::error::docker-compose 不可执行或文件异常"; exit 1; }
[ "$(stat -c%s /usr/share/consolefonts/Lat15-VGA32x16.psf.gz)" -gt 4000 ] \
  || { echo "::error::含 Braille 的 Lat15-VGA32x16.psf.gz 异常"; exit 1; }
test -L /etc/systemd/system/multi-user.target.wants/console-font.service \
  || { echo "::error::console-font.service 未 enable"; exit 1; }
# NPU(rocket) 模块必须保留（之前裁剪段误删过），且模块必须是未压缩的 .ko
ls /lib/modules/"$KVER"/kernel/drivers/accel/rocket/rocket.ko >/dev/null 2>&1 \
  || { echo "::error::rocket NPU module missing"; exit 1; }
if find /lib/modules/"$KVER" -name '*.ko.xz' -print -quit 2>/dev/null | grep -q .; then
  echo "::error::内核模块仍存在 .ko.xz（要求不压缩，保留 .ko）"; exit 1
fi
# 显示驱动 rockchipdrm：现为内建（CONFIG_DRM_ROCKCHIP=y，boot 阶段就要输出 HDMI fbcon/logo），
# 兼容旧的模块形式（.ko 存在或 modules.builtin 里有）
if ! ls /lib/modules/"$KVER"/kernel/drivers/gpu/drm/rockchip/rockchipdrm.ko* >/dev/null 2>&1 \
   && ! grep -qE 'drivers/gpu/drm/rockchip/rockchipdrm\.(o|ko)' /lib/modules/"$KVER"/modules.builtin 2>/dev/null; then
  echo "::error::rockchipdrm missing (neither module nor builtin)"; exit 1
fi
# build 软链必须指向 headers 路径，不能是构建机路径
[ "$(readlink /lib/modules/"$KVER"/build)" = "/usr/src/linux-headers-$KVER" ] \
  || { echo "::error::build 软链未指向 /usr/src/linux-headers-$KVER: $(readlink /lib/modules/$KVER/build)"; exit 1; }
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
echo "Ubuntu Server for RK3588 EVB4-LP4-V10" > /etc/motd
echo "=========== done ==========="
