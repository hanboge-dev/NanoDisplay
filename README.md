# NanoDisplay (ND)

一款轻量（仅 ~3.5 MB）、纯原生、零第三方依赖的 **macOS 外接显示器与桌面音频控制工具**（Swift / AppKit / SwiftUI），专为 Apple Silicon Mac 打造。

A lightweight (~3.5 MB), native, zero-dependency external display & desktop audio controller for Apple Silicon Macs.

---

## 核心特性 / Features

- **智能 HiDPI 推荐与无闪烁切换**：根据外接屏幕的物理尺寸与原生分辨率自动推荐最优 HiDPI 档位；切换分辨率时保留 VRR 可变刷新率状态，告别切换黑屏闪烁。
- **单屏独立系统级 HiDPI 解锁**：支持为任意一台外接显示器单独写入或还原 `/Library/Displays/Contents/Resources/Overrides/` 配置（自动备份原文件，仅按需提权一次，无常驻 root 守护进程），多屏互不干扰。
- **一键 HDR 与双模式亮度控制**：菜单栏直接开关系统原生 HDR；HDR 模式下实时同步 macOS 原生亮度，SDR 模式下通过 Apple Silicon `IOAVService` I2C 走标准 VESA DDC/CI 控制物理亮度、对比度与信号输入源。
- **0% 亮度真正纯黑屏（全键盘兼容）**：开启「允许深度变暗至纯黑屏」后，无论使用罗技键盘（含 Logi Options+）、苹果键盘、系统控制中心还是应用滑块将亮度降至 0%，外接屏都会像 MacBook 一样全屏纯黑，按一下「亮度+」即刻唤醒。
- **一线连智能音频控制与舒适区间**：自动识别当前音频输出设备——直连音箱/蓝牙耳机时走系统原生音频，切换至显示器 HDMI/DP 音频口（接显示器 3.5mm 桌面音箱）时自动无感接管键盘音量键走 DDC/CI；支持自定义**音量舒适区间**（如 `0%–50%`），滑块如实显示真实百分比，键盘 16 格精准细调。
- **原生 Liquid Glass 液态玻璃 OSD**：在 macOS 26/27 上采用苹果官方 `NSGlassEffectView` 渲染，带 144Hz 弹簧逐格丝滑过渡动画；macOS 14–15 自动回退为毛玻璃样式。
- **简洁多屏管理与快捷拖拽排序**：单屏自动隐藏多余联动开关，接入多屏自动显现分屏切换与多屏联动；支持自定义屏幕名称，以及菜单栏最多 4 项快捷清晰度的竖排实时拖拽排序。

---

## 安装与首次打开 / Download & Install

1. 前往本仓库右侧的 **[Releases](../../releases)** 下载最新的 `NanoDisplay-v1.0.0-AppleSilicon.dmg`；
2. 双击挂载 `.dmg` 安装包，将 `NanoDisplay.app` 拖入右侧的 **「Applications（应用程序）」** 文件夹；
3. **首次打开放行说明**：由于个人免费开源项目未购买苹果付费公证（Notarization），首次双击如遇 macOS 提示「无法验证开发者」，任选以下一种方式放行一次即可永久正常使用：
   - **方式 A（图形界面）**：点「完成」关闭提示 → 打开「**系统设置 → 隐私与安全性**」→ 下滑找到「已阻止使用 NanoDisplay」→ 点击 **「仍要打开」**；
   - **方式 B（终端一行命令）**：
     ```bash
     xattr -cr /Applications/NanoDisplay.app
     ```
4. **开启键盘音量控制权限**：如需使用键盘音量键控制显示器 3.5mm 音频口，请在「**系统设置 → 隐私与安全性 → 辅助功能（设备控制与数据访问）**」中允许 NanoDisplay。

---

## 系统要求 / Requirements

- **硬件**：Apple Silicon（M 系列芯片；DDC/CI 硬件控制基于 `IOAVService`，Intel Mac 暂未适配硬件 DDC/CI）
- **系统**：macOS 14.0+（原生 Liquid Glass 液态玻璃 OSD 需 macOS 26.0+）
- **编译环境**：Xcode / Swift 5.10+

---

## 从源码编译 / Build from Source

```bash
# 运行单元测试
swift test

# 编译并打包 NanoDisplay.app（含纯矢量几何 ND 图标生成）
./Scripts/build_app.sh

# 安装到应用程序目录并启动
cp -R NanoDisplay.app /Applications/
open /Applications/NanoDisplay.app
```

> 如果你在本机频繁二次开发重新编译，建议传入自己的 Apple Development 证书签名（`CODESIGN_IDENTITY="<你的证书名>" ./Scripts/build_app.sh`），这样每次重编译更新无需重新勾选系统辅助功能权限。

---

## 架构与透明度说明 / Architecture & Notes

- **零第三方依赖**：纯 Swift + AppKit + SwiftUI 编写，仅链接苹果官方系统框架（`AppKit`、`SwiftUI`、`CoreGraphics`、`CoreAudio`、`IOKit`、`ApplicationServices`、`ServiceManagement`），无联网上报、无遥测。
- **系统私有框架说明**：与同类 macOS 外接屏工具一样，NanoDisplay 在运行时通过 `dlopen` 动态调用部分 macOS 未公开系统框架接口（`IOAVService`、`DisplayServices`、`SkyLight`、`MonitorPanel`）以实现外接屏 DDC/CI、原生 HDR 开关及 VRR 状态识别，因此仅面向开源直接分发，不上架 Mac App Store。

---

## License

本项目采用 **[GNU General Public License v3.0 (GPLv3)](LICENSE)** 协议开源。欢迎免费使用、学习与反馈；如基于本项目修改或二次分发，请遵循 GPLv3 协议同步开源对应代码。
