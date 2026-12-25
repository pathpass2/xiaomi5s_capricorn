# Ubuntu Server 移植集（三台 ARM64 设备）

本仓库为三台 ARM64 设备提供 **Ubuntu Server** 的一键构建流水线（GitHub Actions）。内核、U-Boot、rootfs 均在 Actions 内从源码编译，产出可直接刷机的完整镜像，并发布到 Releases。

默认账户：`pathpass2` / `root`，密码 `1234`（sudo 免密，允许 root SSH 登录）。三台设备均提供 Ubuntu **24.04 (noble)** / **26.04 (resolute)** 两版 rootfs，可二选一或同时构建。

## 设备与流水线总览（5 个 Release）

| # | 设备 / 固件 | 目录 | Workflow | Release Tag |
|---|---|---|---|---|
| 1 | **Redmi K20**（sm7150 / davinci，master 内核） | `sm7150/` | [Build Ubuntu Server — Redmi K20 [master]](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/build-ubuntu-redmik20-master.yml) | `ubuntu-sm7150-davinci-master` |
| 2 | **Redmi K20**（sm7150 / davinci，6.18 内核） | `sm7150/` | [Build Ubuntu Server — Redmi K20 [master]](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/build-ubuntu-redmik20-master.yml)（`kernel_ref=redmik20_visionox_v6.18.0`） | `ubuntu-sm7150-davinci` |
| 3 | **RK3588 EVB4-LP4-V10**（3588主线uboot镜像） | `rk3588/` | [Build Ubuntu Server — 3588主线uboot镜像](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/build-ubuntu-rk3588.yml) | `ubuntu-rk3588-evb4` |
| 4 | **RK3588 EVB4-LP4-V10**（update.img） | `rk3588/` | [Build Ubuntu Server — RK3588 [update.img]](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/build-ubuntu-rk3588-update.yml) | `ubuntu-rk3588-evb4-update` |
| 5 | **Xiaomi Mi 5s**（capricorn / MSM8996 Pro） | `mi5s/` | [Build Ubuntu Server — Xiaomi Mi 5s](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/mi5s.yml) | `ubuntu-xiaomi5s_capricorn` |

共用资源在 `assets/fastfetch/`（登录自动显示的 fastfetch 二进制与配置）。

---

## 一、刷机指南

### Redmi K20（sm7150 / davinci）

K20 的 master 与 6.18 两个内核由同一个 [Build Ubuntu Server — Redmi K20 [master]](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/build-ubuntu-redmik20-master.yml) workflow 通过 `kernel_ref` 选择构建：

- `kernel_ref=master`（默认）：主线内核（7.4）+ `sm7150/patches` 补丁 → 发布到 `ubuntu-sm7150-davinci-master`；
- `kernel_ref=redmik20_visionox_v6.18.0`：6.18 稳定内核、不打补丁 → 发布到 `ubuntu-sm7150-davinci`。

按屏幕类型选 `visionox`（维信诺，默认）或 `samsung`（三星）镜像。U-Boot 默认 USB device（gadget）模式，USB 串口速率 115200（Windows 下 COM 号由系统分配，不固定，例如 COM15 / COM16）。

Release 资产：
- `boot-sm7150-davinci-{visionox,samsung}.img`：boot 分区（systemd-boot，按屏激活对应 dtb）
- `u-boot-sm7150-xiaomi-davinci-{visionox,samsung}.img`：U-Boot 镜像
- `ubuntu-{24.04,26.04}-server-sm7150-davinci-rootfs.img.zip`：rootfs（需 `unzip` 解压；超 2GiB 会带 `.z01` 分卷，`unzip` 自动合并）
- `$KVER-modules.tar.gz`：与本次内核同编译的模块包（WiFi/蓝牙等驱动）
- `linux-headers-*.deb` / `linux-image-*.deb` / `linux-libc-dev-*.deb`：内核 deb 包

以下以**维信诺屏（visionox）**为例，三星屏把文件名中的 `visionox` 换成 `samsung` 即可：

```bash
unzip ubuntu-24.04-server-sm7150-davinci-rootfs.img.zip   # 或 26.04

fastboot erase dtbo
fastboot flash boot  u-boot-sm7150-xiaomi-davinci-visionox.img
fastboot flash cache boot-sm7150-davinci-visionox.img
fastboot flash userdata ubuntu-24.04-server-sm7150-davinci-rootfs.img
fastboot reboot
```

### RK3588 EVB4-LP4-V10

两种固件形态，按需要选择对应 Release 与刷机方式：

**A. 3588主线uboot镜像**（`ubuntu-rk3588-evb4`，完整整盘 GPT 镜像）

资产：`3588-ubuntu{24.04,26.04}.img.zip`（解压得整盘 GPT 镜像：16MiB bootloader + `BOOT` 256MiB + `ROOTFS`）、`MiniLoaderAll.bin`、`ubuntu.cfg`（RKDevTool 导入配置）、`armbian_boot-$KVER.tar.gz`、`rk3588-evb4-lpddr4-v10-boot-$KVER.img`、三个内核 deb、`README.txt`。

```bash
unzip 3588-ubuntu24.04.img.zip      # 分卷则先 cat 3588-ubuntu24.04.img.zip.part* > 3588-ubuntu24.04.img.zip
rkdeveloptool db MiniLoaderAll.bin
rkdeveloptool wl 0 3588-ubuntu24.04.img
rkdeveloptool rd
```

Windows 也可把 `ubuntu.cfg`、`MiniLoaderAll.bin` 与解压后的镜像放同一目录，在 RKDevTool「下载镜像」页「导入配置」→「路径转换」→ 勾选「强制按地址写」后执行。

**B. Android 风格 update.img**（`ubuntu-rk3588-evb4-update`）

资产：`RK3588-ubuntu{24.04,26.04}-update.img.zip`、`rootfs-{24.04,26.04}.img[.zip]`（可单独 dd 到 rootfs 分区）、`boot.img`、`uboot.img`、`MiniLoaderAll.bin`、`ubuntu.cfg`、三个内核 deb。

Windows 用 RKDevTool「升级固件」选择解压后的 `update.img`；Linux 用 `upgrade_tool UF RK3588-ubuntu24.04-update.img`。也可按 `ubuntu.cfg` 分分区刷写。

### Xiaomi Mi 5s（capricorn）

在 Actions 选 **mi5s**，可配置内核分支（默认 `msm8996-stable-6.19.y`）、CJKTTY 补丁、固件、Clang 编译器。资产：`boot.img`（内核 + initrd）、`rootfs-{24.04,26.04}.zip`、`modules.tar.gz`、`Image.gz`、`dtb.tar.gz`、内核 deb 与 headers tar.gz。

```bash
unzip rootfs-24.04.zip          # 或 rootfs-26.04.zip，得到 rootfs.img
fastboot flash boot  boot.img
fastboot flash userdata rootfs.img
fastboot reboot
```

> 超过 GitHub 单文件 2GiB 限制的资产会自动压缩或分卷（`.zip.part*` / `.z01`），先 `cat *.part* > <文件名>` 合并、`unzip` 解压后再刷。

---

## 二、构建来源与参数

| 设备 | 内核 | U-Boot | rootfs |
|---|---|---|---|
| Redmi K20 | `pathpass2/linux`：`master`（7.4 + 本仓库补丁）或 `redmik20_visionox_v6.18.0` | `pathpass2/sm7150-uboot` `master` | ubuntu-base 24.04 / 26.04 |
| RK3588（3588主线uboot镜像） | `pathpass2/linux` `master` | `pathpass2/u-boot` `master`（BL31 + DDR） | ubuntu-base 24.04 / 26.04 |
| RK3588（update.img） | `pathpass2/linux` `master` | `rockchip-linux/u-boot` `next-dev` | ubuntu-base 24.04 / 26.04 |
| Mi 5s | `msm8996-mainline/linux` `msm8996-stable-6.19.y`（Clang/LLD） | 设备自带 bootloader，abootimg 组 boot.img | Ubuntu 底包 + 设备 overlay |

所有 workflow 均为手动 `workflow_dispatch`（mi5s 另支持 `repository_dispatch`），互不依赖、可并行触发。通用输入：`rootfs_versions`（`24.04+26.04` / `24.04` / `26.04`）、`kernel_ref`、`uboot_ref`、`apt_mirror`。

- 工具链统一使用 ARM GNU 14.2（`aarch64-none-linux-gnu-`）；内核 deb 用 `make bindeb-pkg` 生成，与 Release 一同上传，rootfs 内已安装配套 headers 供编译第三方模块。
- Redmi K20 默认内核 cmdline 仅 `console=tty0 loglevel=4`；`g_serial` 由内核内建提供 USB ACM 串口（115200，COM 号不固定），内核 err/warn 与 systemd 日志通过用户空间服务转发到该串口，不注册 `ttyGS0` 为内核 console。

---

## 三、设备端功能

**三台设备共用**
- 登录自动运行 `fastfetch`（root / `pathpass2` 两账户），盲文点阵 ASCII 图 + 自定义五色配色；
- 中文 locale（`zh_CN.UTF-8`）、时区 `Asia/Shanghai`、虚拟终端大字号/盲文字体；
- 音量下键切换 `buffyboard` 屏幕虚拟键盘，开机自动扩容 rootfs、`chrony` 校时、SSH / NetworkManager / 蓝牙自启；
- 预装 `util-linux-extra`、`wget`、Docker CE 与最新版 `docker-compose`（aarch64 可执行文件），`pathpass2` 已加入 `docker` 组，可直接运行 `docker` / `docker-compose` 命令。

**Redmi K20 专属**
- 电源键短按息屏/亮屏（`kb-toggle` + `screenctl`）、长按 3 秒关机；`fb-restore` / `fb-boot-console` 保证 7.4 冷启动与亮屏时 DPU encoder 正确使能；
- WiFi WCN3990（配 `qrtr-ns` / `rmtfs` / `pd-mapper` / `tqftpserv`）、蓝牙 WCN3990（含 `bootmac` 与设备树补丁）；
- 内建 `g_serial` 提供 USB ACM 串口（115200，Windows 下 COM 号由系统分配，不固定），`kmsg-console.service` + journald 转发把内核/系统日志送到串口。

**Xiaomi Mi 5s 专属**
- 电源键短按（<3s 松开）息屏/亮屏（`power-key` 守护 → `volmenu key enter` → `screenctl toggle`，菜单打开时作「确认」），长按 ≥3s 直接 `poweroff` 关机；logind 与 hkdm 的电源键处理均设为 ignore，避免重复触发；
- 音量上打开 `volmenu` 终端菜单（屏幕灭时先点亮），音量下切换 `buffyboard` 虚拟键盘；
- `screenctl` 息屏真正下电面板（`fb0/blank=4` 并解绑 fbcon），亮屏恢复 fbcon、盲文字体与保存的亮度。

**RK3588 专属**
- armbian 风格 `BOOT` 分区与 `extlinux`/`boot.scr` 引导，AP6275P WiFi 固件本地化，模块不压缩。

---

## 四、仓库结构

```
.
├── .github/workflows/
│   ├── build-ubuntu-redmik20-master.yml      # Redmi K20（kernel_ref=master / 6.18，两个 Release）
│   ├── build-ubuntu-rk3588.yml               # 3588主线uboot镜像（完整整盘）
│   ├── build-ubuntu-rk3588-update.yml        # RK3588 update.img
│   └── mi5s.yml                              # Xiaomi Mi 5s
├── assets/fastfetch/                         # 共用 fastfetch 二进制 + config.jsonc
├── sm7150/
│   ├── configure-chroot.sh                   # rootfs 配置与收尾断言
│   ├── sm7150_defconfig / patches/           # 内核配置与设备树/蓝牙补丁
│   ├── bootaa64.efi / pmos.conf              # systemd-boot 引导
│   ├── consolefonts/ / wifi-debs/            # 盲文字体、WiFi 用户空间 deb
│   └── overlay/                              # screenctl、kb-toggle、fb-restore、kmsg-console、buffyboard 等服务与源码
├── rk3588/                                   # bootloader、firmware、引导与脚本
└── mi5s/                                     # defconfig、firmware、power-key 守护、摄像头 tuning、补丁与设备端工具
```

---

## 五、致谢

- Linux 主线及 msm8996 / sm7150 / rk3588 上游社区；
- armbian 社区（RK3588 引导文件参考）。
