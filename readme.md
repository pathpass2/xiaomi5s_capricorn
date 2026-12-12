# Ubuntu Server 移植集（三台设备）

本仓库为三台 ARM64 设备提供 **Ubuntu Server** 的一键构建流水线（GitHub Actions）：
内核、U-Boot、rootfs 全部源码编译，产出可直接刷机的完整镜像。

| 设备 | 目录 | Workflow | 刷机方式 |
|---|---|---|---|
| **Xiaomi Mi 5s**（capricorn / MSM8996 Pro） | `mi5s/` | [mi5s](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/mi5s.yml) | fastboot（boot.img + rootfs.img） |
| **Redmi K20**（sm7150 / davinci） | `sm7150/` | [Build Ubuntu Server — Redmi K20](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/build-ubuntu-redmik20.yml) | fastboot（按屏选 visionox/samsung 镜像） |
| **RK3588 EVB4-LP4-V10** | `rk3588/` | [Build Ubuntu Server — RK3588](https://github.com/pathpass2/xiaomi5s_capricorn/actions/workflows/build-ubuntu-rk3588.yml) | 瑞芯微 upgrade tool（整盘 img 分卷） |

三台设备共用的东西放在 `assets/fastfetch/`（登录自动显示的系统信息）。

---

## 一、快速上手（刷机用户）

### Xiaomi Mi 5s
1. Actions → **mi5s** → **Run workflow**（默认参数即可：capricorn / 6.19.y / clang）；
2. 等构建完成，下载 Release 资产：
   - `boot.img`：内核 + initrd（fastboot 刷入 boot 分区）；
   - `rootfs-24.04.zip` / `rootfs-26.04.zip`：Ubuntu 24.04 / 26.04 rootfs（GitHub 单文件 2GB 上限故压缩；刷前 `unzip` 得 rootfs.img）；
   - 三个内核 deb 包（`linux-headers` / `linux-image` / `linux-libc-dev`，`dpkg -i` 手动更新用）。
3. 刷机：
   ```
   unzip rootfs-24.04.zip     # 或 rootfs-26.04.zip，得到 rootfs.img

   # 登录：账户 pathpass2 / root，密码 1234
   fastboot flash boot  boot.img
   fastboot flash userdata rootfs.img
   fastboot reboot
   ```

### Redmi K20（sm7150）
1. Actions → **Build Ubuntu Server — Redmi K20** → **Run workflow**；
2. 下载 Release 资产（按屏选）：
   - `boot-sm7150-davinci-{visionox,samsung}.img`：boot 分区（systemd-boot，各自激活自己的 dtb）；
   - `u-boot-sm7150-xiaomi-davinci-{visionox,samsung}.img`：U-Boot（fastboot 刷 boot 分区）；
   - `ubuntu-{24.04,26.04}-server-sm7150-davinci-rootfs.img`：rootfs；
   - 三个内核 deb 包。
3. 刷机（fastboot，U-Boot 默认 USB device 模式）：
   ```
   fastboot erase dtbo
   fastboot flash boot  u-boot-sm7150-xiaomi-davinci-<屏>.img
   fastboot flash cache boot-sm7150-davinci-<屏>.img
   fastboot flash userdata ubuntu-24.04-server-sm7150-davinci-rootfs.img
   fastboot reboot
   ```

### RK3588 EVB4-LP4-V10
1. Actions → **Build Ubuntu Server — RK3588** → **Run workflow**；
2. 下载 Release 资产：
   - `3588-ubuntu{24.04,26.04}.img.part*`：完整整盘镜像（GPT：bootloader + BOOT 分区 + ROOTFS 分区），先合并分卷 `cat *.part* > 3588-ubuntu24.04.img`；
   - `MiniLoaderAll.bin`：瑞芯微 Loader 模式初始化镜像；
   - 三个内核 deb 包。
3. 刷机（瑞芯微 upgrade tool / rkdeveloptool，Loader 模式）：
   ```
   rkdeveloptool db MiniLoaderAll.bin
   rkdeveloptool wl 0 3588-ubuntu24.04.img
   rkdeveloptool rd
   ```

**通用说明**
- 默认用户 `pathpass2`，密码见构建时的 `ROOTFS_PASSWORD` secret（未设置则 `1234`）；
- rootfs 已集成 **fastfetch**（root / pathpass2 两账户登录自动显示）、内核模块与固件；
- 超 2GiB 的 rootfs 自动压缩（`.xz`/`.gz`）或分卷（`.part*`，`cat` 合并），刷前处理。

---

## 二、构建流程

每台设备一个独立 workflow（互不依赖，可并行触发）：

| 设备 | 内核 | U-Boot | rootfs |
|---|---|---|---|
| Mi 5s | msm8996-mainline/linux `msm8996-stable-6.19.y`（clang 19 + LLD） | —（设备自带 bootloader，abootimg 组 boot.img） | 基于固定 release 的 Ubuntu 22.04 rootfs.img |
| Redmi K20 | sm7150-mainline/linux `v7.1_rc3`（gcc） | sm7150-mainline/u-boot `tauchgang`（EFI stub 引导，visionox/samsung 两版） | ubuntu-base（24.04 + 26.04 两版） |
| RK3588 | pathpass2/linux `master`（rk3588_defconfig） | pathpass2/u-boot `master`（BL31 + DDR TPL v1.11） | ubuntu-base（24.04 + 26.04 两版） |

- **headers 安装**：三台设备都用小米5s 的方法——`make bindeb-pkg` 产出正规 deb，rootfs 内 `dpkg -i` 安装（`/usr/src/linux-headers-*` 供编译第三方模块），deb 同时作为 Release 资产上传；
- **RK3588 引导**：armbian 式 extlinux/boot.scr（dtb 已编辑移除 mmcblk0p3 厂商分区引用），整盘 GPT 镜像；
- **Redmi K20**：boot.img 按屏（visionox / samsung）分两份，各自激活自己的 dtb。

---

## 三、仓库结构

```
repo/
├── .github/workflows/
│   ├── mi5s.yml                    # Xiaomi Mi 5s 构建
│   ├── build-ubuntu-redmik20.yml   # Redmi K20 (sm7150) 构建
│   └── build-ubuntu-rk3588.yml     # RK3588 EVB4 构建
├── assets/
│   └── fastfetch/                  # 三台共用：arm64 二进制 + config.jsonc + ascii logo
├── mi5s/                           # Xiaomi Mi 5s
│   ├── firmware/                   # qcom 固件（a225/a300/a330/a420/a506…）
│   ├── patch/                      # CJKTTY + capricorn 设备树/摄像头补丁
│   ├── camera-config/              # imx378 / ov4689 摄像头 tuning
│   ├── capricorn_defconfig
│   ├── apply.sh / mkboot.sh 等旧脚本
│   ├── img/                          # 摄像头演示图
│   └── overlay/ + usr/ + scripts/ + eg/   # 设备端工具（hkdm / buffyboard / console-keys）
├── sm7150/                         # Redmi K20
│   ├── bootaa64.efi                # systemd-boot EFI 加载器
│   └── pmos.conf                   # boot 分区 loader 配置
└── rk3588/                         # RK3588 EVB4
    ├── MiniLoaderAll.bin            # 瑞芯微 Loader 初始化镜像
    ├── armbianEnv.txt / boot.cmd / boot.scr   # armbian 引导
    ├── extlinux.conf / fstab
    ├── firmware/                    # tspi 固件（本地化：AP6275P WiFi + rk3566 brcmfmac）
    └── scripts/
```

---

## 四、致谢

- 内核主线社区（ msm8996 / sm7150 / rk3588 upstream）；
- [kschen202115/Port_Debian_for_capricorn](https://github.com/kschen202115/Port_Debian_for_capricorn)（小米5s 移植起点）；
- armbian 社区（rk3588 引导文件参考）。
