# NanoDisplay

一款轻量（Universal 通用安装包仅 **3.6 MB**）、纯原生、零第三方依赖、零遥测的 **macOS 外接显示器与全设备音频控制工具**（Swift / AppKit / SwiftUI），同时支持 **Apple Silicon（M 系列）与 Intel Mac**，内置 **简体中文 / 繁體中文 / English / 日本語** 实时切换（默认跟随系统）。

A lightweight (3.6 MB Universal DMG), pure-native, zero-dependency, zero-telemetry external display & audio controller for **Apple Silicon & Intel Macs**, with live localization (Simplified Chinese / Traditional Chinese / English / Japanese, Follow System by default).

![NanoDisplay 主界面与菜单栏弹窗](docs/images/hero-showcase.png)

---

## 核心特性 / Features

- **多屏联动中心（v1.0.1 新增）**：连接 2 台及以上显示器时，侧边栏顶部自动出现「多屏联动」中心；支持**按屏幕自由勾选参与联动**、自由组合联动项（亮度 / 对比度 / HDR / 多屏共有分辨率），并可一键对比各屏快捷分辨率差异、单次密码批量补齐副屏缺失的 HiDPI 档位；关闭联动时拓展模式自动跟随鼠标所在屏，镜像模式可指定键盘主控屏。
- **真实物理信号源自动识别（v1.0.1 新增）**：通过 VESA MCCS `0xF3` Capabilities 协议自动读取每台显示器真实可用的物理接口（仅显示实际存在的 DP / HDMI / USB-C 端口，不再盲猜），菜单栏一键切换。
- **智能 HiDPI 推荐与无闪烁异步切换**：根据外接屏的物理尺寸、原生像素与比例（支持 2K / 4K / 5K / 高 PPI Retina / 32:9 & 21:9 带鱼屏）自动推荐最优 4 档清晰度；异步切屏并保留 VRR 可变刷新率状态，稳固不卡顿、不闪烁；菜单栏快捷 4 项原地切换不跳行，支持宽/高模糊搜索（如直接输 `2048` 或 `1152`）与跨页同步「仅清晰模式 (HiDPI)」。
- **单屏独立 HiDPI 解锁 + 分辨率滑块选档**：内置分辨率档位滑块与一键平滑清晰缩放，支持为单台外接显示器独立写入或还原 `/Library/Displays/Contents/Resources/Overrides/` 配置（自动备份原文件，仅按需提权一次，无常驻 root 守护进程），实时标注每档的生效状态（已生效 / 系统上限 / 需重插或重启）。
- **一键 HDR、双模式亮度控制与深度压暗**：菜单栏直接开关系统原生 HDR；HDR 模式下实时同步 macOS 原生亮度，SDR 模式下支持 Apple Silicon `IOAVService` 与 Intel `IOFramebuffer/IOI2CInterface`（Beta）标准 VESA DDC/CI 控制物理亮度与对比度；支持深度压暗至画面纯黑（点击亮度条左侧太阳图标或按键盘亮度减至 0%；OLED / AMOLED 屏可压至纯黑，普通 LCD 屏因背光原因会带轻微余光）。
- **全音频设备控制与自定义音量上限**：自动识别当前音频输出设备——Mac 内置扬声器、外接/蓝牙/USB 音箱耳机以及显示器 HDMI/DP 音频口（接显示器 3.5mm 桌面音箱）全部支持键盘直接调音；支持**自定义最大音量上限**（如 `0–16%` / `0–30%`），设定后自动细化键盘 16 格步长，防手滑爆音且低音量更细腻。
- **原生 Liquid Glass 液态玻璃 OSD**：在 macOS 26/27 上采用苹果官方 `NSGlassEffectView` 渲染，带 144Hz 弹簧逐格过渡动画；macOS 14–15 自动回退为经典毛玻璃样式。
- **纯原生安全更新与端到端加密离线诊断**：支持应用内断点续传更新（校验 SHA-256 与大小，遇 GitHub API 限流自动切换零限流直链通道）；平时完全不联网，遇到硬件疑难可一键导出经 Apple `CryptoKit`（X25519 + AES-256-GCM）脱敏加密的 `.ndlog` 诊断包，导出前可随时点击「预览内容」核对全部明文。

<table>
  <tr>
    <td width="50%">
      <img src="docs/images/hidpi-unlock.png" alt="HiDPI 缩放解锁与分辨率滑块" />
      <p align="center"><sub>单屏独立 HiDPI 解锁 · 分辨率滑块选档</sub></p>
    </td>
    <td width="50%">
      <img src="docs/images/sound-comfort.png" alt="全音频设备控制与音量上限" />
      <p align="center"><sub>全音频设备通用 · 自定义最大音量上限</sub></p>
    </td>
  </tr>
</table>

---

## 安装与首次打开 / Download & Install

1. 前往本仓库右侧的 **[Releases](../../releases)** 下载最新的 `NanoDisplay-v1.0.1-Universal.dmg`（同时支持 M 系列与 Intel Mac，仅 3.6 MB）；
2. 双击挂载 `.dmg` 安装包，将 `NanoDisplay.app` 拖入右侧的 **「Applications（应用程序）」** 文件夹；
3. **首次打开放行说明**：由于个人免费开源项目未购买苹果付费公证（Notarization），首次双击如遇 macOS 提示「无法验证开发者」，任选以下一种方式放行一次即可永久正常使用：
   - **方式 A（图形界面）**：点「完成」关闭提示 → 打开「**系统设置 → 隐私与安全性**」→ 下滑找到「已阻止使用 NanoDisplay」→ 点击 **「仍要打开」**；
   - **方式 B（终端一行命令）**：
     ```bash
     xattr -cr /Applications/NanoDisplay.app
     ```
4. **开启键盘音量/亮度控制权限**：点击弹窗或设置页顶部的「去开启」，按系统设置旁悬浮的引导卡片将 NanoDisplay 拖入「**辅助功能（设备控制与数据访问）**」列表并打开开关即可。

---

## 系统要求 / Requirements

- **硬件**：Apple Silicon（M1/M2/M3/M4 系列）与 Intel Mac（Universal 通用架构；Intel 硬件 DDC/CI 为 Beta 支持）
- **系统**：macOS 14.0+（已在 macOS 14 Sonoma / macOS 15 Sequoia / macOS 27 单双屏环境实测验证；原生 Liquid Glass 液态玻璃 OSD 需 macOS 26.0+）
- **编译环境**：Xcode / Swift 5.10+

---

## 从源码编译 / Build from Source

```bash
# 运行全部 38 项单元测试与并发/模糊压力测试
swift test

# 编译 Universal 双架构（arm64 + x86_64）NanoDisplay.app
BUILD_UNIVERSAL=1 ./Scripts/build_app.sh

# 打包带 Retina 引导背景的 Universal DMG 安装包
SKIP_BUILD=1 ./Scripts/build_dmg.sh 1.0.1

# 安装到应用程序目录并启动
cp -R NanoDisplay.app /Applications/
open /Applications/NanoDisplay.app
```

> 如果你在本机频繁二次开发重新编译，建议传入自己的 Apple Development 证书签名（`CODESIGN_IDENTITY="<你的证书名>" ./Scripts/build_app.sh`），这样每次重编译更新无需重新勾选系统辅助功能权限。

---

## 架构与透明度说明 / Architecture & Notes

- **零第三方依赖、零遥测**：纯 Swift + AppKit + SwiftUI 编写，仅链接苹果官方系统框架（`AppKit`、`SwiftUI`、`CoreGraphics`、`CoreAudio`、`IOKit`、`CryptoKit`、`Security`、`ApplicationServices`、`ServiceManagement`），无任何统计上报或后台追踪。
- **系统私有框架说明**：与同类 macOS 外接屏工具一样，NanoDisplay 在运行时通过 `dlopen` 动态调用部分 macOS 未公开系统框架接口（`IOAVService`、`DisplayServices`、`SkyLight`、`MonitorPanel`）以实现外接屏 DDC/CI、原生 HDR 开关及 VRR 状态识别，因此仅面向开源直接分发，不上架 Mac App Store。

---

## License

本项目采用 **[GNU General Public License v3.0 (GPLv3)](LICENSE)** 协议开源。欢迎免费使用、学习与反馈；如基于本项目修改或二次分发，请遵循 GPLv3 协议同步开源对应代码。
