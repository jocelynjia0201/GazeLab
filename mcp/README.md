# GazeLab 本机 MCP 扩展接入指南

`mcp/gazelab_mcp.py` 是一个**零第三方依赖**（仅用 Python 3 标准库）的本机 MCP stdio 服务。它通过当前用户私有的 Unix Domain Socket（默认 `~/Library/Caches/GazeLab/mcp.sock`，权限 `0600` + 同用户 UID 校验）向运行中的 GazeLab 发起**只读查询**。

## 暴露的 4 个只读工具

| 工具名 | 作用 | 主要参数 |
| --- | --- | --- |
| `get_gaze_status` | 查询 GazeLab 在线、追踪、实时注视状态与屏幕尺寸 | 无 |
| `get_gaze_focus` | 查询当前实时注视点与最近 2 秒内的稳定停顿点 | `lookback_ms`（200–2000，默认 1500） |
| `get_gaze_crop` | 按需单帧截取注视点周围的局部 PNG 图（纯内存返回，排除 GazeLab 自身窗口，需系统录屏权限） | `width`（160–800，默认 440）、`height`（120–600，默认 260）、`lookback_ms`、`crosshair`（默认 `true`） |
| `get_gaze_element` | 查询已获辅助功能授权应用的只读控件角色、标签与边界（硬拦截密码框，绝不读输入正文） | `lookback_ms`（200–2000，默认 1500） |

---

## 第一步：在 GazeLab 中手动开启

1. 打开 `GazeLab-2.16.5.app`（或在完整版菜单栏「注视」中勾选「允许本机 MCP 只读查询」）；
2. 在引导页或主界面中开启 **「摄像头」** 权限，打开 **「眼动追踪」** 并完成一次校准（校准后自动记住，以后重启免重校）；
3. 打开 **「MCP 助手接口」** 开关（默认关闭；关掉开关或退出应用会立刻删除本地 Socket）；
4. 如需使用局部截图或控件读取，按引导页第 2 步开启可选权限：
   - **录屏与系统录音**（供 `get_gaze_crop` 按需单帧截取注视区域，首次开启需重开一次 GazeLab 生效）；
   - **系统与 App 保护覆盖**（macOS 27.3+）或 **辅助功能**（macOS 15–26，供 `get_gaze_element` 只读控件名称）。

---

## 第二步：1 分钟命令行自检（无需配置 Agent 即可先验）

```sh
# 1. 验证在线状态与实时注视 / 最近 2 秒停顿坐标
python3 mcp/gazelab_mcp.py --check

# 2. 验证局部高清截图（仅手动自检时保存到新 PNG 文件，正常 MCP 查询不写盘）
python3 mcp/gazelab_mcp.py --save-test-crop /tmp/gazelab-crop.png

# 3. 验证已授权应用的只读控件读取（密码框会自动拦截）
python3 mcp/gazelab_mcp.py --check-element
```

---

## 第三步：没有 Skydive？接入 Antigravity / Claude Code（CC）/ Codex / Cursor

不需要任何看屏软件——这些本身看不到你实时屏幕的 Agent 接入 GazeLab MCP 后，会在你发问时**按需读取注视坐标并截取你盯着的那一小块高清画面**（支持 2 秒停顿记忆，切回输入框打字回车照样能准确命中刚才看的位置）。

将下面配置中的 `<GAZELAB_REPO>` 替换为你本机的 GazeLab 目录绝对路径即可。

### 1. Antigravity（`~/.gemini/config/mcp_config.json`）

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
保存后，在 Antigravity 右上角 **`... → MCP Servers`** 刷新并确认 `gazelab` 已连接（可看到 4 个工具）。

### 2. Claude Code（CC）

一行命令直接添加（或写入项目根目录 `.mcp.json`，格式同上）：

```sh
claude mcp add gazelab -- python3 "<GAZELAB_REPO>/mcp/gazelab_mcp.py"
```

### 3. Cursor（`~/.cursor/mcp.json` 或项目 `.mcp.json`）

使用与上面 Antigravity 相同的 `mcpServers` JSON 配置。

### 4. Codex CLI（`~/.codex/config.toml`）

```toml
[mcp_servers.gazelab]
command = "python3"
args = ["<GAZELAB_REPO>/mcp/gazelab_mcp.py"]
```

### 日常怎么提问最顺手

- **语音边看边问**：眼睛盯着屏幕上的任意报错、文档、图表或按钮，直接说「看看我正盯着这块是什么意思 / 帮我修一下这个报错」。
- **打字提问（利用 2 秒停顿记忆）**：先把问题打好停在回车前 → 眼睛看稳屏幕上的目标（停约 0.3 秒）→ 直接按回车发送，Agent 会自动调用 `get_gaze_crop`（和 `get_gaze_element`）把你刚才盯着的那一小块看清再作答。

---

## 隐私与安全边界

- **默认关闭**：只有用户主动开启「本机 MCP」开关后才监听本地 Socket，关闭或退出即刻删除。
- **不落盘、不后台录屏**：`get_gaze_crop` 只在收到明确调用时单帧抓取并纯内存编码返回；日常 MCP 调用不会把任何截图或坐标写入硬盘。
- **只读、不代点击**：所有工具均标记 `readOnlyHint: true`，不移动鼠标、不点击、不激活窗口。
- **敏感拦截**：`get_gaze_element` 会沿控件祖先链逐层检查，命中密码框（`AXSecureTextField` / `secure`）立即返回 `blocked_sensitive`，且从不读取 `AXValue`。
- **可见内容提示**：`get_gaze_crop` 会将裁切区域内的可见画面返回给调用方（调用方可能发往其使用的模型），请只在适合分享的画面上开启使用。
