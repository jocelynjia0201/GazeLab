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
- **本机 MCP 扩展（2.16.0 已内置）**：默认关闭；手动打开后，支持 MCP 的编码与桌面 Agent（Antigravity、Claude Code、Codex、Cursor 等）可只读查询状态、实时注视与最近 2 秒停顿点、按需局部截图及已授权应用控件。详见[本机 MCP 接入指南](mcp/README.md)。

---

## 核心特性（当前最新：2.16.5）

### 1. 极简注视光圈 + 固定尺寸暗夜玻璃引导与本机 MCP 模式（`GazeLab-2.16.5.app`，`-D TRACKING_ONLY -D SOLID_RING -D EDGE_RING -D STEADY_RING`）
- **固定 `380×520` 暗夜玻璃同壳窗口**：首次打开在固定 `380×520` 深色玻璃光学风窗口内走完三屏极简引导（欢迎 → 开启权限 → 三步上手），翻页及展开拖拽指引时窗口尺寸零变化、底栏按钮位置完全固定；支持摄像头按需弹窗、屏幕录制与 macOS 27.3「系统与 App 保护覆盖」（旧版「辅助功能」）按需展开可拖拽 `.app` 图标指引与实时权限状态检测；完成后原地切换为日常主界面（顶部光学状态卡、眼动追踪开关、MCP 助手接口开关及权限摘要、固定底栏校准按钮与右上角 `?` 重开引导入口），不收音、不移动鼠标、不自动点击。
- **9＋4 点倒计时校准与跨重启复用**：按一次空格后在蓝点外围显示 2 秒青色进度圆环（支持 2 秒内短眨眼不断开，单点两分钟未确认自动关闭相机）；校准成功后仅将拟合数学参数保存至本机私有文件 `~/Library/Application Support/GazeLab/calibration.json`（`0700`/`0600`、防软链原子写入，不含原始音视频或视线轨迹），下次打开应用拨开「眼动追踪」且屏幕配置一致时自动复用，除非手动点击「校准」或菜单栏「清除已保存校准」。
- **宽姿态连续续跟 + 四边框直达**：
  - 常规范围内使用本机 2D 眼部回归 + 连续头动补偿 + 菜单栏「换了坐姿 · 看中心校正」；
  - 离开常规范围时（眼距比 `0.58–1.80` 物理近远对称、大角度偏头/侧移）由开源 BlazeGaze CoreML 模型（ANE/GPU 加速）接管宽姿态回退，结合 3 帧边界迟滞防乒乓与远距离独立防抖；
  - 取消贴边 85–100 点空气墙，蓝圈圆心可直达画面四条边框与四个角（`±6%` 窄边带防抖贴边，超出 6% 看向屏外仍立即隐藏）。
- **防闪灭与 60fps 顺滑稳圈（2.16.5 优化 `-D STEADY_RING`）**：在显示层保留 `280ms` 短眨眼/掉帧与单帧跳点保持（避免频繁闪灭，真离屏 ≥280ms 仍干脆隐藏），分离捕获时间与 60fps 渲染插值时钟并采用速度自适应死区 + 1€ 滤波（静止稳住微抖、移动时死区归零以 60fps 丝滑跟手）；动画滤波绝不回流校准、点击或 MCP 坐标真值。

### 2. 完整实验模式（默认 `GazeLab-Local.app`）
保留全部既有实验与替代路径：
- **Skydive 辅助模式**：「开始注视光圈（带虚线偏移提醒）」、「自动框选（紫框贴控件边界）」、「看着说（本机离线普通话按『这个/这里』时间定格目标）」。
- **本机桌面语音控窗**：9 点校准后语音「锁定这里 / 锁定鼠标 / 鼠标过来 / 切换应用 / 窗口靠左·靠右·铺满·还原」。
- **1.1 内置四区图表与键盘替代路径**：支持点击、离线普通话改图、眼动改图及 `B / L / S / C / Z / Space` 键盘操作。

---

## 隐私与安全边界

- **采集和处理**。摄像头和麦克风的原始内容不保存、不上传。开启本机 MCP 后，调用方可按需获取局部截图，具体范围见下文。
- **用户主动开启**：仅在点击开启追踪或校准时才请求相机/麦克风授权，退出即停止硬件采集。
- **无自动点击**：注视光圈模式仅绘制视觉提示，不移动鼠标、不模拟点击、不读取外部输入框内容。
- **实验验证边界（截至 2.16.5）**：
  - **已通过**：196 条本机离线 Swift 合成测试（含 `STEADY_RING` 45ms 推理延迟下 60fps 顺滑插值、180ms 短眨眼/单帧跳点 0 闪灭、280ms 离屏隐藏、静止抖动路径减少 65.3% 与大扫视 ~117ms 到位、固定 `380×520` 布局与底栏按钮坐标一致性、三屏引导状态机、被动只读权限轮询、拖拽 `.app` 文件 URL 校验、跨重启校准持久化与防篡改/防软链、`GazeBridge` Unix Socket 权限/UID 校验、2 秒停顿缓冲、局部裁切与密码框硬拦截）、17 条 Python MCP 协议与 CLI 端到端测试、6 组 `-warnings-as-errors` 编译、567 张公开多姿态照片与 900 帧公开录像离线回放；并在 macOS 27.3 真机完成 `2.16.0` MCP CLI 三项自检（实时坐标、880×520 Retina 局部图、跨应用控件读取）。
  - **尚未完成正式盲测**：`2.16.5` 60fps 丝滑稳圈实机手感、`2.16.3` 暗夜玻璃风与拖拽授权、`2.16.1` 重启免校准待真机实测；尚未进行大规模真人盲测，也尚未完成 Skydive 端到端实测。**实线蓝圈在大幅换姿时仍可能有偏移，发点击指令前请先肉眼核对位置。**

---

## 本机 MCP 扩展：没有 Skydive，如何配合 Antigravity / Claude Code（CC）/ Cursor / Codex 使用

如果你**没有 Skydive** 等实时看屏软件，只用 **Antigravity、Claude Code（CC）、Cursor 或 Codex** 这类本身看不到桌面的 Agent 工具，GazeLab 内置的本机只读 MCP 服务可以让它们在**你提问时按需读取你正盯着的那一小块屏幕**：

- **不需要持续录屏**：Agent 平时完全看不到你的桌面；只有当你发问时，它才会调用 `get_gaze_focus`（查坐标）、`get_gaze_crop`（按需单帧截取注视点周围约 `440 × 260` 屏幕点的高清局部图，自动隐藏蓝圈、纯内存不落盘）和 `get_gaze_element`（读已授权窗口下的按钮/控件名，强制拦截密码框且不读 `AXValue`）。
- **支持 2 秒停顿记忆**：打字提问时，先写好问题停在回车前，眼睛看稳目标约 0.3 秒再按回车——即使切回或移开视线，Agent 依然能精准命中你刚才盯住的位置；配合语音输入边看边说体验更顺畅。

### 3 步快速接入（完整说明见 [mcp/README.md](mcp/README.md)）

1. **打开 GazeLab 开关与权限**：在 `GazeLab-2.16.5.app` 中打开 **「眼动追踪」** 与 **「MCP 助手接口」**；若需局部截图与控件名，按引导页第 2 步开启「录屏与系统录音」与「系统与 App 保护覆盖（macOS 27.3+ / 旧版为辅助功能）」。
2. **在你的 Agent 中注册 `mcp/gazelab_mcp.py`**（零第三方依赖，仅用系统自带 `python3`；将 `<GAZELAB_REPO>` 替换为你的本地目录路径）：
   - **Antigravity**（写入 `~/.gemini/config/mcp_config.json`，随后在右上角 `... → MCP Servers` 刷新确认）：
     ```json
     {
       "mcpServers": {
         "gazelab": {
           "command": "python3",
           "args": ["<GAZELAB_REPO>/mcp/gazelab_mcp.py"]
         }
       }
     }
     ```
   - **Claude Code（CC）**（终端一行添加，或在项目根目录 `.mcp.json` 使用上面相同 JSON）：
     ```sh
     claude mcp add gazelab -- python3 "<GAZELAB_REPO>/mcp/gazelab_mcp.py"
     ```
   - **Cursor**：在 `~/.cursor/mcp.json` 或项目 `.mcp.json` 中使用与 Antigravity 相同的 JSON。
   - **Codex CLI**（写入 `~/.codex/config.toml`）：
     ```toml
     [mcp_servers.gazelab]
     command = "python3"
     args = ["<GAZELAB_REPO>/mcp/gazelab_mcp.py"]
     ```
3. **直接提问**：眼睛看着屏幕上的报错、文档段落、图表或按钮，直接问 Agent：*「看看我刚才看着的那块区域，这是什么问题 / 帮我改一下」*。

*(隐私提醒：本机 MCP 默认关闭，关闭开关或退出应用即刻删除私有 Unix Socket；`get_gaze_crop` 会将裁切区域内的可见画面返回给调用方，请只在适合分享的页面开启使用。)*

手动命令行自检（无需配置 Agent 即可先验）：

```sh
python3 mcp/gazelab_mcp.py --check
python3 mcp/gazelab_mcp.py --check-element
python3 mcp/gazelab_mcp.py --save-test-crop /tmp/gazelab-test.png
```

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

### 构建极简独立版（如 `GazeLab-2.16.5.app`）
极简宽姿态版本依赖开源 MIT 许可的 BlazeGaze CoreML 模型（源自 [WebEyeTrack](https://github.com/RedForestAI/WebEyeTrack) 与 [MacGaze](https://github.com/AACTools/MacGaze/releases/tag/v0.1.0-assets)）。出于仓库轻量与资产归属考虑，本仓库**不包含**二进制模型权重，请自行下载 `blazegaze.mlmodelc` 放至 `.build/posture23/blazegaze.mlmodelc/`（校验值见 [Tests/Posture/assets.sha256](Tests/Posture/assets.sha256)），然后运行：
```sh
GAZELAB_OUTPUT=../GazeLab-2.16.5.app ./Source/build.command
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
| `Source/DesktopSession.swift` | 桌面会话管理、本机校准持久化、菜单栏与权限流 |
| `Source/Onboarding.swift` / `Source/UI.swift` / `Source/main.swift` | 固定 `380×520` 暗夜玻璃风三屏引导与主窗（`TrackingDelegate`）及完整版控制台（`Delegate`） |
| `Source/DesktopActions.swift` / `Source/MacControl.swift` | 光标定位、应用切换、窗口调整与按应用控件读取 |
| `Source/MarkerTracker.swift` / `Source/Reference.swift` / `Source/SpokenReference.swift` | 自动框选紫框、按指代词时间回溯目标 |
| `Source/GazeBridge.swift` / `Source/GazeBridgeMedia.swift` / `mcp/gazelab_mcp.py` | 本机只读查询、局部图和控件信息过滤 |
| `Source/*Tests.swift` / `Tests/` | 离线合成测试、窗口模拟测试与公开多姿态回放脚本 |

---

## 许可协议

- 本项目源码采用 [MIT License](LICENSE)。
- 选配的 BlazeGaze 模型转换与研究代码归属原项目，遵循 MIT License（见 [Tests/Posture/WebEyeTrack-LICENSE.txt](Tests/Posture/WebEyeTrack-LICENSE.txt)）。公开研究数据集（如 Schmitz et al. CC BY 4.0、EOTT GPLv3 等）仅用于本地离线评估，不包含在本仓库内。
