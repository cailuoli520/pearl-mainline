# pearl-mainline

Redmi Note 12T Pro（Pearl / MT6895）的内核构建与启动镜像项目。

**当前方案：我们的 Pearl 7.3 分支源码（含源码内配置）+ Ubuntu 默认 Clang/LLVM，同次构建官方 Xaga initramfs 并封装 boot/vendor_boot；同时用 Droidspaces 的 Arch Linux rootfs 二次打包同内核模块的 F2FS rootfs 镜像。** 历史产物的版本、大小、hash、Android 头字段和工具链版本，不作为新构建的固定前提。

项目的试错、rootfs 尝试和方案变化放在 [history.md](history.md)，本页只说明现在怎么使用。

## 1. 构建内核

打开 [Actions → Build Pearl kernel, initramfs, boot images and release](https://github.com/cailuoli520/pearl-mainline/actions/workflows/build-kernel.yml)，点击 **Run workflow**。

修改并提交以下内容到 `main` 也会触发构建：

- [scripts/build-kernel.sh](scripts/build-kernel.sh)：构建脚本。
- [scripts/pack-boot.py](scripts/pack-boot.py)：按 stock 模板封装启动镜像。
 - [scripts/pack-rootfs.sh](scripts/pack-rootfs.sh)：用 Droidspaces Arch Linux rootfs 二次打包 rootfs 镜像。
 - [rootfs-overlay](rootfs-overlay)：rootfs 首启、sysctl 等 overlay。
- [stock](stock)：原厂 boot/vendor_boot 模板。
- [build-kernel.yml](.github/workflows/build-kernel.yml)：Actions 工作流。

| 项目 | 当前做法 |
|---|---|
| 源码 | 每次浅克隆 [Pearl 内核仓库](https://github.com/cailuoli520/linux) 的默认分支，在发布信息中记录实际分支名和提交号 |
| initramfs | 使用 [Xaga 上游](https://github.com/MT6895-Mainline/initramfs/tree/xaga-mt6895) 最新源码及其 Makefile，在挂载前自动扩容 Pearl 的 F2FS 根文件系统 |
| 配置 | 在内核源码中依次合并 `arm64 defconfig`、`xaga.config` 和 `pearl.config`，再执行 `olddefconfig` |
| Runner | GitHub 托管 `ubuntu-26.04-arm`，原生 ARM64 |
| 工具链 | Ubuntu 默认无版本号 `clang llvm lld`，不固定 Clang 版本 |
| 编译 | `-j4`；内核通过 `ccache clang` 使用 Actions 缓存（上限 2 GB，按运行恢复最近缓存），先构建官方 initramfs，再构建 Pearl 内核、DTB 和同次模块 |
| 镜像封装 | 使用 AOSP mkbootimg/avbtool，从 stock 读取参数，封装同次载荷为 boot/vendor_boot |
| rootfs | 默认下载 Droidspaces `Arch-Minimal-Kernel-5.10-and-up`，装入同次构建的内核模块并二次打包为 F2FS sparse 镜像 |
| 发布 | 构建与打包成功后自动创建 GitHub Release |
| 错误处理 | `set -euo pipefail`，任一步失败立即停止并保留日志 |

默认流程从个人 Pearl 分支和同树配置构建。需要对照测试其他源码或配置时，可在 Run workflow 表单填写 `kernel_repo` / `kernel_ref` 和 `config_repo` / `config_ref`；配置覆盖会把指定 ref 的 `defconfig`、`xaga.config`、`pearl.config` 一起用于本次构建。留空即使用默认值。

不附加逐模块解析、二次解压、远端摘要复核等验收脚本，也不在本机 WSL 构建。

Pearl 的上游是 [MT6895-Mainline 的 Xaga 7.3 分支](https://github.com/MT6895-Mainline/linux/tree/7.3-mt6895-xiaomi-xaga)。开发时把上游更新合入个人仓库的 Pearl 分支，Actions 从该分支构建。共用配置和设备树直接引用同一份内核源码中的 Xaga 文件，Pearl 只补充板级差异。手动编译时请按以下顺序合并。

```bash
make ARCH=arm64 LLVM=1 defconfig
scripts/kconfig/merge_config.sh -m .config \
  arch/arm64/configs/xaga.config arch/arm64/configs/pearl.config
make ARCH=arm64 LLVM=1 olddefconfig
```

## 2. 版本与产物

版本格式为：

```text
<内核基础版本>-<内核 commit 前12位>
```

例如 `7.3.6-<内核 commit 前12位>`，仅表示版本格式，不固定后续源码版本。

脚本设置对应的 `CONFIG_LOCALVERSION`，关闭 `CONFIG_LOCALVERSION_AUTO`，并显式传入空 `LOCALVERSION=`，避免旧的 `++` 后缀。模块目录和归档使用同一个版本名。

Release 包含：

```text
Image
Image.gz
initramfs.cpio.lz4
boot.img
vendor_boot.img
pearl.dtb
modules-<release>.tar.zst
rootfs-pearl-arch-minimal-f2fs-<release>.sparse.img
rootfs-pearl-arch-minimal-f2fs-<release>.sparse.img.gz
rootfs-info.txt
kernel.config
kernel.release
System.map
Module.symvers
build-info.txt
```

**使用同一 Release 的内核和模块。** 配置或工具链不同的两次构建，即使版本名相同，也不混用模块。

[查看 Releases](https://github.com/cailuoli520/pearl-mainline/releases) · [查看 Actions 日志](https://github.com/cailuoli520/pearl-mainline/actions)

## 3. 原厂模板：stock

[stock](stock) 保存来自 `pearl_images_OS3.0.3.0.VLHCNXM_15.0/images` 的五份原件：

- [boot.img](stock/boot.img)
- [vendor_boot.img](stock/vendor_boot.img)
- [vbmeta.img](stock/vbmeta.img)
- [vbmeta_system.img](stock/vbmeta_system.img)
- [vbmeta_vendor.img](stock/vbmeta_vendor.img)

这些文件作为封装输入，保持原版。需要禁用 AVB 标志时，另生成三个 vbmeta 的派生副本，不覆盖 stock 原件。DTBO 沿用设备对应 ROM 的原厂镜像；当前仓库没有加入 DTBO 文件。

## 4. boot 与 vendor_boot 封装

**Actions 在内核和 initramfs 构建完成后，自动封装 boot.img 与 vendor_boot.img，并用 Droidspaces Arch rootfs 二次打包 F2FS rootfs 镜像，与其他同次产物一起发布。** stock 原件和手机现有镜像不会被改写。

封装使用：

```text
本次构建的 Image.gz
+ 本次官方 Xaga initramfs.cpio.lz4
+ stock 原厂模板
→ boot.img / vendor_boot.img
```

- **boot**：从原厂头部取得参数，替换为本次内核和 Linux initramfs。
- **vendor_boot**：沿用原厂完整 DTB 容器、地址、cmdline、bootconfig 和 ramdisk 表，用同一份 initramfs 替换平台片段，保留片段的 type/name/board ID。其他 recovery/DLKM 片段如存在则保持原载荷；长度、偏移与对齐由官方打包工具维护。
- **设备树**：内核构建的 Pearl DTB 与 vendor_boot 的原厂 DTB 区是两件事，不把 Linux DTB 直接当成原厂模板替换。
- **AVB**：生成 Linux 镜像时使用 `NONE` hash footer；三个 vbmeta 的禁用副本单独处理。生成 footer 是封装步骤，不追加验收流程，也不是 OEM 重新签名。

Android 版本、补丁日期、地址、盐、props、rollback 与逻辑分区容量分别从对应 stock 模板取值，不再照抄旧样本的硬编码参数。新镜像正常重算 hash/footer，不复用原镜像的 digest、签名或旧载荷长度。原厂 GKI 签名只对应原厂载荷；本流程不提供 GKI 重签参数，新无签名 Linux boot v4 的签名长度由 mkbootimg 正常生成 0。

[pack-boot.py](scripts/pack-boot.py) 使用 AOSP 参数导出列表调用 mkbootimg，再调用 avbtool；任何正常构建或封装命令失败就停止。只处理输入模板，不追加输出二次解包、hash 对比、ELF 扫描或刷机步骤。

### initramfs 来源

Actions 每次从 [官方 initramfs 仓库的 `xaga-mt6895` 分支](https://github.com/MT6895-Mainline/initramfs/tree/xaga-mt6895)克隆最新源码，执行上游 `make clean` 和 `make`，生成 **newc cpio + legacy LZ4** 格式的 `initramfs.cpio.lz4`。编译复用现有 Ubuntu Clang/LLD，通过 Makefile 的 `CC` 参数指定 AArch64 目标。

构建时用 [patch-initramfs.py](scripts/patch-initramfs.py) 接入挂载前扩容，将 `BOOT_PARTITION` 的两处挂载都设为 F2FS。打包脚本把 ARM64 的 `resize.f2fs` 和共享库放入 ramdisk。上游救援入口、分区路径和 nvdata 挂载方式保持原样。Release 的 `build-info.txt` 记录内核和 initramfs 的源码版本。构建流程不刷写手机，实机启动情况需单独确认。

**使用边界：当前 Xaga initramfs 启动代码会尝试清零 EXPDB 分区的前 4 字节，默认路径为 `/dev/sdc11`。这里原样保留该行为，不改写 Pearl 的分区映射，生成 Android 格式的 boot/vendor_boot 不代表已完成 Pearl 实机适配。**

### 双 USB 串口与启动日志

正常开机时用 Type-C 数据线连接电脑。USB 控制器就绪并与电脑完成枚举后，同一台设备会提供两个 CDC ACM 串口。保持 TCPM 自动切换数据角色。音量加键仍进上游 ADB 救援，音量减键保留第二启动入口。

| 接口 | 手机端 | 电脑端示例 | 用途 |
|---|---|---|---|
| 第一个 ACM | `/dev/ttyGS0` | `/dev/ttyACM0` | 免登录输出本次启动的内核消息 |
| 第二个 ACM | `/dev/ttyGS1` | `/dev/ttyACM1` | 进入 Arch 后用系统账户和密码登录 |

在 Linux 上分别打开两个终端。下例使用 `picocom`，参数为 115200、8N1、无流控。Windows 可在设备管理器中查看实际分配的 COM 号。串口编号随主机而变，登录提示未显示时按回车。

```bash
picocom -b 115200 /dev/ttyACM0
picocom -b 115200 /dev/ttyACM1
```

`pearl-usb` 在 F2FS 扩容前异步启动，从 `/dev/kmsg` 读取仍留在内核缓冲区的早期消息。最近 2 MiB 保存在 `/run` 的内存环形缓冲中，拔线重接后可以回放。Arch 的 `pearl-usb.service` 按消息序号接续，复用原有 USB 绑定。若根分区挂载失败，早期日志仍可输出，登录口须等 Arch 启动。

USB 枚举前的死机可通过 XAGR 或 Ramoops 事后定位。重启后可查看 `/sys/fs/pstore/`，记录能否保留取决于重启方式和固件。日志口不会自动导出上次启动的日志。

**只连接可信电脑。** 日志口无需认证，可能包含敏感信息。首次登录请执行 `passwd` 更改镜像的默认密码。使用同一 Release 的 boot、vendor_boot 和 rootfs 获得完整的日志接续与登录功能。

## 5. rootfs

Actions 默认在 boot/vendor_boot 之后，用 [Droidspaces rootfs builder](https://github.com/Droidspaces/Droidspaces-rootfs-builder) 的 Arch Linux rootfs 二次打包 rootfs 镜像：

```text
Droidspaces Arch rootfs (默认 Arch-Minimal-Kernel-5.10-and-up，按 rootfs.json 校验 SHA256)
  + 本次 Release 的 modules-<release>.tar.zst（解到 /usr/lib/modules/<release> 并 depmod）
  + rootfs-overlay（首启机器 ID/SSH host key、sysctl）
  + 默认账户、fstab、hostname 等 boot 配置
  → mkfs.f2fs + sload.f2fs 填充 → Android sparse → .gz
  → rootfs-pearl-arch-minimal-f2fs-<release>.sparse.img (+ .gz)
```

- Workflow 的 `rootfs` 可选 `arch-minimal`（默认）、`arch-base`、`arch-bspwm`、`none`。`rootfs_size` 设置初始镜像大小，默认 `8G`，无需按手机容量调整。
- 默认只创建 `root` 用户（UID/GID 0，密码 `1234`，home `/root`，SSH 允许 root 密码登录），不再创建 `mobian`。可通过本地环境变量 `ROOTFS_USER`、`ROOTFS_PASSWORD` 覆盖（`ROOTFS_USER=` 空值跳过创建）；其他用户名仍按 UID 1000 的普通账户创建。
- rootfs 使用 F2FS，label `archpearl`，fstab 以 `LABEL=archpearl / f2fs defaults,noatime,errors=remount-ro` 挂载；首启 `mt6895-firstboot.service` 只生成新的 machine-id / SSH host key。
- **首次启动自动扩容**。配套 initramfs 在第一次挂载 userdata 前执行 `resize.f2fs`，把卷标为 `archpearl` 的根文件系统扩到该分区的可用容量。扩满后再开机会跳过这一步。首次扩容期间请保持供电。若本地自定义卷标，自动扩容会跳过该卷。
- 默认不内置厂商固件（Droidspaces rootfs 不含）；启动时官方 Xaga initramfs 会把自带固件和 nvdata 里的 WIFI/BT 数据复制进 rootfs。本地需要预置固件时可用 `ROOTFS_FIRMWARE=/path`。
- 本地重打需要 root、`f2fs-tools`、`pigz`、`cpio` 和 `lz4`。将同一 Release 的 `kernel.release`、`modules-<release>.tar.zst` 和 `initramfs.cpio.lz4` 放入 `out/`，再执行 `sudo env ROOTFS_VARIANT=arch-minimal bash scripts/pack-rootfs.sh`。可通过 `ROOTFS_TARBALL` 指定本地底包。
- 刷写：解压 `.sparse.img.gz` 后 `fastboot flash userdata rootfs-pearl-arch-minimal-f2fs-<release>.sparse.img`（会清空 userdata 数据）。

旧的 rootfs 仍可独立制作并放入设备根分区。

### Pearl rootfs skill

[pearl-rootfs](.agents/skills/pearl-rootfs/SKILL.md) 已整理原生 ARM64 编译机的 KDE Plasma Mobile 配方、中文/账户/镜像设置，以及双 USB ACM 日志和命令登录通道。它省略耗时的 Okular 手机前端源码构建与额外验收，使用同一 Release 的内核和模块。

在 DSH 中以本仓库为工作目录时，默认项目技能目录 `.agents/skills` 可发现 `pearl-rootfs`；调用后按需读取配方和源码资源。该 skill 是手工构建方法，不会单独触发内核 Actions，也没有安装或修改全局 Agent preset。

USB 方案会编译新的小型 CINIT/helper，并以既有 ramdisk 作为固件/CPIO 基础重新封装；启动失败保留救援，成功后接续 rootfs 的普通账户登录。完整说明与资源见 [skill 目录](.agents/skills/pearl-rootfs)。

既有 Arch Linux ARM、Omarchy Mobile 和 Nura + Phosh 的尝试、完成情况与遗留问题，见 [项目历程](history.md)。历史系统跑通的功能不自动算作新内核、新 rootfs 的实机结果。

---

[![](https://img.shields.io/badge/powered_by-dsh-4D6BFE?style=flat-square&logo=deepseek&logoColor=white)](https://github.com/deepseek-ai/deepseek-harness)
