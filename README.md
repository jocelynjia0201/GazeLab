# GazeLab

**GazeLab** 是一个面向 Apple Silicon Mac 的纯本机眼动注视与语音协作实验项目（无第三方 Swift 依赖，基于 Swift / AppKit / SwiftUI / Vision / CoreML）。

核心探索目标：仅用笔记本内置摄像头，在屏幕上绘制一个低延迟、顺滑的可见注视光圈，配合桌面多模态助手（如 Skydive）或本机离线语音，让你看着屏幕上的内容直接说「帮我看下这个」「点这里」，无需外接眼动仪，也不上传原始摄像头画面或音频。

- [Skydive 配合方式与交互模式说明](docs/Skydive.md)
- [完整离线验证与版本演进记录](docs/Verification.md)
- [换坐姿与低头对照实验（2.12 / 2.13 / 2.14 / EOTT）](docs/Posture-2.14.md)

---

## 定位与通用兼容性

GazeLab 本质上是一个**系统级、透明穿透、只读共享的屏幕视觉定位层**，不依赖任何 AI 产品的私有接口。只要配合工具能通过屏幕共享或截屏“看到屏幕”，就天然兼容：

- **实时看屏 + 语音助手**：如 Skydive、Gemini Live / AI Studio Stream Realtime、ChatGPT 桌面端看屏模式及其他支持实时屏幕共享的多模态助手。只需给出简短约定：*「我说『这个/这里』时指屏幕上蓝色光圈中心附近的内容；不要点击光圈本身，仅在圈心明确指向唯一目标时操作。」*
- **基于截屏的桌面操控 Agent**：如 Claude Computer Use 及各类 GUI Agent，截屏即可直接看到蓝圈指向位置，点击自动穿透光圈落到底层目标。
- **非 AI 场景**：远程会议/结对编程/录屏讲解时的免鼠标视线指示，或配合快捷键截屏提问工具自动高亮关注位置。
- **后续方向（规划中，尚未实现）**：未来可选提供标准本机 MCP 工具，供支持 MCP 的编码与桌面 Agent 按需读取当前注视焦点，实现一套接口通吃，而不绑定单一产品。

---

## 核心特性（当前最新：2.15.4）

### 1. 极简注视光圈模式（`GazeLab-2.15.4.app`，`-D TRACKING_ONLY -D SOLID_RING -D EDGE_RING`）
- **极简双控件小窗**：300×132 小窗，仅提供「眼动追踪」开关与「校准」按钮；不收音、不查控件、不移动鼠标、不自动点击。
- **9＋4 点倒计时校准与会话缓存**：按一次空格后在蓝点外围显示 2 秒青色进度圆环（支持 2 秒内短眨眼不断开，单点两分钟未确认自动关闭相机）；同一屏幕下关闭再开启追踪直接复用内存校准结果，退出应用即清空。
- **宽姿态连续续跟 + 四边框直达**：
  - 常规范围内使用本机 2D 眼部回归 + 连续头动补偿 + 菜单栏「换了坐姿 · 看中心校正」；
  - 离开常规范围时（眼距比 `0.58–1.80` 物理近远对称、大角度偏头/侧移）由开源 BlazeGaze CoreML 模型（ANE/GPU 加速）接管宽姿态回退，结合 3 帧边界迟滞防乒乓与远距离独立防抖；
  - 取消贴边 85–100 点空气墙，蓝圈圆心可直达画面四条边框与四个角（`±6%` 窄边带防抖贴边，超出 6% 看向屏外仍立即隐藏）。
- **液态平滑光圈**：快速扫视时自然拉长、停稳收圆、反复扫读减缓横移、大跳两帧确认；动画位置绝不回流校准或点击判断。

### 2. 完整实验模式（默认 `GazeLab-Local.app`）
保留全部既有实验与替代路径：
- **Skydive 辅助模式**：「开始注视光圈（带虚线偏移提醒）」、「自动框选（紫框贴控件边界）」、「看着说（本机离线普通话按『这个/这里』时间定格目标）」。
- **本机桌面语音控窗**：9 点校准后语音「锁定这里 / 锁定鼠标 / 鼠标过来 / 切换应用 / 窗口靠左·靠右·铺满·还原」。
- **1.1 内置四区图表与键盘替代路径**：支持点击、离线普通话改图、眼动改图及 `B / L / S / C / Z / Space` 键盘操作。

---

## 隐私与安全边界

- **纯本机处理**：不保存、不上传摄像头画面、麦克风录音或屏幕截图，不申请录屏权限。
- **用户主动开启**：仅在点击开启追踪或校准时才请求相机/麦克风授权，退出即停止硬件采集。
- **无自动点击**：注视光圈模式仅绘制视觉提示，不移动鼠标、不模拟点击、不读取外部输入框内容。
- **实验验证边界（截至 2.15.4）**：
  - **已通过**：165 条本机离线合成测试（含短眨眼、边界迟滞、远距离防抖、四边框/四角到达与屏外隐藏）、5 组 `-warnings-as-errors` 编译、567 张公开多姿态照片与 900 帧公开录像离线回放。
  - **尚未完成正式盲测**：尚未进行大规模真人盲测，也尚未完成 Skydive 对 `2.15.x` 新光圈的端到端隔离实测。**实线蓝圈在大幅换姿时仍可能有偏移，发点击指令前请先肉眼核对位置。**

---

## 环境要求与本地构建

- **系统与硬件**：Apple Silicon Mac，macOS 15 或更新版本（98 点面部特征需 macOS 27 及系统支持，低版本自动回退 76 点）。
- **工具链**：Xcode Command Line Tools（`swiftc`），无第三方包管理器依赖。

### 运行离线自测（无 GUI、不开相机和麦克风）
```sh
./Source/test.command
```

### 构建默认完整版（`GazeLab-Local.app`）
需要本机已有的 `Apple Development` 签名身份（若无证书，测试副本可显式指定 `GAZELAB_SIGN_IDENTITY=-` 和独立输出路径）：
```sh
./Source/build.command
```

### 构建极简独立版（如 `GazeLab-2.15.4.app`）
极简宽姿态版本依赖开源 MIT 许可的 BlazeGaze CoreML 模型（源自 [WebEyeTrack](https://github.com/RedForestAI/WebEyeTrack) 与 [MacGaze](https://github.com/AACTools/MacGaze/releases/tag/v0.1.0-assets)）。出于仓库轻量与资产归属考虑，本仓库**不包含**二进制模型权重，请自行下载 `blazegaze.mlmodelc` 放至 `.build/posture23/blazegaze.mlmodelc/`（校验值见 [Tests/Posture/assets.sha256](Tests/Posture/assets.sha256)），然后运行：
```sh
GAZELAB_OUTPUT=../GazeLab-2.15.4.app ./Source/build.command
```

### 登录图形桌面后的隐藏窗口测试（模拟输入，不抓桌面、不开相机）
```sh
./Source/window-test.command
./Source/window-test.command --tracking
```

---

## 主要源码结构

| 文件 | 职责 |
| --- | --- |
| `Source/Engine.swift` | 摄像头取帧、双眼特征提取、四区分类、离线普通话识别 |
| `Source/Tracking.swift` | Vision 76 点 / 98 点面部特征与对照 |
| `Source/EyeModel.swift` | CoreML BlazeGaze 模型加载（ANE/GPU 优先，失败回退 CPU）与特征读取 |
| `Source/ScreenMap.swift` | 屏幕归一化坐标拟合、外圈锚点、受限无偏增益补偿 |
| `Source/FollowCalibration.swift` | 9＋4 点空格触发 2 秒倒计时校准与短眨眼容忍 |
| `Source/HeadPose.swift` | 头部姿态度量、常规与对称宽姿态范围、坐姿记录 |
| `Source/FollowPoseTracker.swift` | 连续头动偏移估计、短眨眼恢复与纯内存分项诊断计数 |
| `Source/HeightEvidence.swift` | 校准期俯仰变化复核与单眼异常交叉检查 |
| `Source/PoseCue.swift` | 宽姿态 BlazeGaze 回退、边界迟滞、远距离防抖与 `PassiveRing` |
| `Source/FollowRing.swift` / `Source/LiquidRing.swift` | 光圈防抖滤波、液态拉长动画与贴边/直达四边绘制 |
| `Source/DesktopSession.swift` | 桌面会话管理、内存校准缓存、菜单栏与权限流 |
| `Source/UI.swift` / `Source/main.swift` | 极简双控件小窗（`TrackingDelegate`）与完整版控制台（`Delegate`） |
| `Source/DesktopActions.swift` / `Source/MacControl.swift` | 光标定位、应用切换、窗口调整与按应用控件读取 |
| `Source/MarkerTracker.swift` / `Source/Reference.swift` / `Source/SpokenReference.swift` | 自动框选紫框、按指代词时间回溯目标 |
| `Source/*Tests.swift` / `Tests/` | 165 条离线合成测试、窗口模拟测试与公开多姿态回放脚本 |

---

## 许可协议

- 本项目源码采用 [MIT License](LICENSE)。
- 选配的 BlazeGaze 模型转换与研究代码归属原项目，遵循 MIT License（见 [Tests/Posture/WebEyeTrack-LICENSE.txt](Tests/Posture/WebEyeTrack-LICENSE.txt)）。公开研究数据集（如 Schmitz et al. CC BY 4.0、EOTT GPLv3 等）仅用于本地离线评估，不包含在本仓库内。
