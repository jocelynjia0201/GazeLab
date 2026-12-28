#!/usr/bin/env python3
"""GazeLab M2. One local, read-only request per connection. stdout is MCP-only by default."""

import argparse
import base64
import json
import os
import pathlib
import socket
import stat
import sys


VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
LOOKBACK = {"type": "integer", "minimum": 200, "maximum": 2000, "default": 1500}
# 800 x 600 points at 2x can reach 7.68 MB before PNG compression and base64.
CROP_LIMIT = 12 * 1024 * 1024
TOOLS = [
    {
        "name": "get_gaze_status",
        "description": "查询 GazeLab 在线、追踪、实时注视状态和屏幕尺寸。不会开启追踪。",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "get_gaze_focus",
        "description": (
            "只读查询蓝圈的实时位置与最近停顿。x、y 从屏幕左上角按比例计算，"
            "screen_x、screen_y 为全局屏幕点，pixel_x、pixel_y 为当前屏幕像素。"
            "recent_only 仅指过去的位置。注视不代表用户授权点击。"
        ),
        "inputSchema": {
            "type": "object",
            "properties": {"lookback_ms": LOOKBACK},
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "get_gaze_crop",
        "description": (
            "按需截取注视区域一次，会将可见内容交给调用方。需已有录屏权限。"
            "尺寸和 crop_rect 用屏幕点，准星位置用图内像素，均从左上角起算。"
            "最近停顿指过去的位置，图片是当前画面。注视不授权点击。"
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "width": {"type": "integer", "minimum": 160, "maximum": 800, "default": 440},
                "height": {"type": "integer", "minimum": 120, "maximum": 600, "default": 260},
                "lookback_ms": LOOKBACK,
                "crosshair": {"type": "boolean", "default": True},
            },
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "get_gaze_element",
        "description": "只读查询注视处已授权应用的控件标签和位置。拦截密码框，不读取输入值，不点击。",
        "inputSchema": {"type": "object", "properties": {"lookback_ms": LOOKBACK}, "additionalProperties": False},
        "annotations": {"readOnlyHint": True},
    },
]
SCHEMAS = {tool["name"]: tool["inputSchema"]["properties"] for tool in TOOLS}


def offline():
    return {
        "online": False, "state": "unavailable", "tracking_active": False,
        "has_live_gaze": False, "current": None, "recent_fixation": None,
        "message": "GazeLab 离线或连接不可用，请打开 GazeLab 并开启「本机 MCP」。",
    }


def query(op, **arguments):
    request = json.dumps({"op": op, **arguments}).encode()
    limit = CROP_LIMIT if op == "crop" else 16384
    if len(request) > 4096:
        return {"ok": False, "error": "请求过长"}
    try:
        path = pathlib.Path(os.environ.get("GAZELAB_MCP_SOCKET", "~/Library/Caches/GazeLab/mcp.sock")).expanduser()
        entry = path.lstat()
        if not stat.S_ISSOCK(entry.st_mode) or entry.st_uid != os.getuid():
            return offline()
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(6 if op == "crop" else 2)
            client.connect(str(path))
            client.sendall(request + b"\n")
            with client.makefile("rb") as stream:
                line = stream.readline(limit + 1)
        if len(line) > limit or not line.endswith(b"\n"):
            return offline()
        result = json.loads(line)
        if not isinstance(result, dict) or type(result.get("ok")) is not bool:
            return offline()
        if op == "element":
            keys = {"ok", "state"}
            if result.get("state") == "permission_required":
                keys.update(("app_name", "reason"))
            elif result.get("state") == "found":
                keys.update(("app_name", "bundle_id", "window_title", "role", "subrole", "title", "description", "frame"))
            elif result.get("state") == "unavailable":
                keys.add("reason")
            result = {key: value for key, value in result.items() if key in keys}
        if result.get("state") == "unavailable":
            result.setdefault("reason", "暂无有效注视点。")
        result.setdefault("online", True)
        return result
    except (OSError, ValueError, RuntimeError, OverflowError):
        return offline()


def error(request_id, code, message):
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}


def rpc(request):
    if not isinstance(request, dict) or request.get("jsonrpc") != "2.0" or not isinstance(request.get("method"), str):
        return error(None, -32600, "请求格式错误")
    if "id" not in request:
        return None  # Includes notifications/initialized. Never reply to notifications.
    request_id = request["id"]
    if type(request_id) not in (str, int):
        return error(None, -32600, "请求编号无效")
    method = request["method"]
    params = request.get("params", {})
    if not isinstance(params, dict):
        return error(request_id, -32602, "参数应为对象")
    if method == "initialize":
        version = params.get("protocolVersion")
        result = {
            "protocolVersion": version if version in VERSIONS else VERSIONS[0],
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "gazelab", "version": "0.1.0"},
        }
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": TOOLS}
    elif method == "tools/call":
        name = params.get("name")
        args = params.get("arguments", {})
        if not isinstance(args, dict):
            return error(request_id, -32602, "工具参数应为对象")
        if not isinstance(name, str) or name not in SCHEMAS:
            return error(request_id, -32602, "未知工具")
        schema = SCHEMAS[name]
        if set(args) - schema.keys():
            return error(request_id, -32602, "工具参数包含未知字段")
        arguments = {}
        for key, spec in schema.items():
            value = args.get(key, spec["default"])
            if spec["type"] == "boolean":
                if type(value) is not bool:
                    return error(request_id, -32602, f"{key} 必须是布尔值")
            elif type(value) is not int or not spec["minimum"] <= value <= spec["maximum"]:
                return error(request_id, -32602, f"{key} 必须是 {spec['minimum']} 到 {spec['maximum']} 之间的整数")
            arguments[key] = value
        op = name[len("get_gaze_"):]
        data = query(op, **arguments)
        content = []
        image = data.pop("image_base64", None)
        if op == "crop" and data.get("ok") and image:
            content.append({"type": "image", "data": image, "mimeType": "image/png"})
        content.append({"type": "text", "text": json.dumps(data, ensure_ascii=False)})
        result = {"content": content}
    else:
        return error(request_id, -32601, "未知方法")
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def serve():
    for line in sys.stdin.buffer:
        try:
            response = rpc(json.loads(line))
        except (ValueError, RecursionError):
            response = error(None, -32700, "无法解析 JSON")
        if response is not None:
            print(json.dumps(response, ensure_ascii=True), flush=True)


def location(point):
    if not isinstance(point, dict):
        return "无"
    if "pixel_x" in point and "pixel_y" in point:
        return f"({point['pixel_x']}, {point['pixel_y']}) 像素"
    if "screen_x" in point and "screen_y" in point:
        return f"({point['screen_x']}, {point['screen_y']}) 屏幕点"
    return f"({point.get('x', '?')}, {point.get('y', '?')}) 屏幕比例"


def check(ms, as_json):
    data = query("focus", lookback_ms=ms)
    if as_json:
        print(json.dumps(data, ensure_ascii=False))
    elif not data["online"]:
        print(data["message"] + " 实时注视和最近停顿均不可用。")
    else:
        state = {"settled": "已停稳", "moving": "移动中", "recent_only": "仅有最近停顿",
                 "unavailable": "暂无落点"}.get(data.get("state"), "未知")
        if not data.get("tracking_active"):
            state = "追踪未开启或尚未就绪"
        recent = data.get("recent_fixation")
        detail = location(recent)
        if isinstance(recent, dict):
            detail += f"（{recent.get('age_ms', '?')} 毫秒前，持续 {recent.get('duration_ms', '?')} 毫秒）"
        print(f"GazeLab 在线，{state}。实时注视 {location(data.get('current'))}，最近 {ms / 1000:g} 秒停顿 {detail}。")


def report_problem(data):
    states = {"unavailable": "暂无有效注视点。", "permission_required": "目标应用尚未授权。",
              "blocked_sensitive": "已拦截敏感控件，未返回文字。", "no_element": "此处没有可读取的控件。"}
    print(data.get("error") or data.get("message") or data.get("reason") or
          states.get(data.get("state"), "查询失败，请重试。"))


def save_test_crop(path, width, height, ms):
    data = query("crop", width=width, height=height, lookback_ms=ms, crosshair=True)
    if not data.get("ok") or not data.get("image_base64"):
        report_problem(data)
        return
    try:
        png = base64.b64decode(data["image_base64"], validate=True)
        if not png.startswith(b"\x89PNG\r\n\x1a\n"):
            raise ValueError
        with open(path, "xb", opener=lambda name, flags: os.open(name, flags, 0o600)) as output:
            output.write(png)
    except FileExistsError:
        print("文件已存在，请换一个新的文件名。")
        return
    except (ValueError, OSError):
        print("图片无效或无法写入，请检查保存位置。")
        return
    source = "最近停顿" if data.get("source") == "recent_fixation" else "实时注视"
    print(f"已保存局部截图 {path}，{data.get('image_width')} × {data.get('image_height')} 像素，来自{source}。")


def check_element(ms, as_json):
    data = query("element", lookback_ms=ms)
    if as_json:
        print(json.dumps(data, ensure_ascii=False))
        return
    if data.get("state") != "found":
        report_problem(data)
        return
    roles = {"AXButton": "按钮", "AXTextField": "输入框", "AXTextArea": "文本框",
             "AXCheckBox": "复选框", "AXLink": "链接", "AXStaticText": "文字"}
    role = data.get("role", "")
    label = data.get("title") or data.get("description") or "无标签"
    print(f"你看向了「{data.get('app_name', '未知应用')}」中的{roles.get(role, '控件')}「{label}」。")
    if data.get("window_title"):
        print(f"所在窗口为「{data['window_title']}」。")
    frame = data.get("frame")
    if isinstance(frame, dict):
        print(f"左上角在 ({frame.get('x')}, {frame.get('y')})，大小为 {frame.get('width')} × {frame.get('height')} 屏幕点。")


def main():
    parser = argparse.ArgumentParser(description="查询 GazeLab 的本机注视位置")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--check", action="store_true", help="自检一次后退出")
    modes.add_argument("--check-element", action="store_true", help="查看注视处的只读控件信息")
    modes.add_argument("--save-test-crop", type=pathlib.Path, help="手动保存一次局部截图到新的 PNG 文件")
    parser.add_argument("--width", type=int, default=440, help="截图宽度，160 到 800 屏幕点")
    parser.add_argument("--height", type=int, default=260, help="截图高度，120 到 600 屏幕点")
    parser.add_argument("--lookback-ms", type=int, help="自检回看时长，200 到 2000 毫秒")
    parser.add_argument("--json", action="store_true", help="自检输出 JSON")
    args = parser.parse_args()
    if args.lookback_ms is None:
        args.lookback_ms = 2000 if args.check else 1500
    if not 200 <= args.lookback_ms <= 2000:
        parser.error("回看时长应在 200 到 2000 毫秒之间")
    if args.check:
        check(args.lookback_ms, args.json)
    elif args.check_element:
        check_element(args.lookback_ms, args.json)
    elif args.save_test_crop:
        if args.save_test_crop.suffix.lower() != ".png":
            parser.error("请指定以 .png 结尾的新文件名")
        if not 160 <= args.width <= 800 or not 120 <= args.height <= 600:
            parser.error("截图宽度应在 160 到 800 之间，高度应在 120 到 600 之间")
        save_test_crop(args.save_test_crop, args.width, args.height, args.lookback_ms)
    else:
        serve()


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        sys.exit(0)
