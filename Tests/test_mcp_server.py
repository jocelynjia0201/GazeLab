"""Drive the real stdio server against a private mock socket, without launching GazeLab."""

import base64
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
import zlib


SERVER = Path(__file__).resolve().parents[1] / "mcp" / "gazelab_mcp.py"
SCREEN = {"x": 0, "y": 0, "width": 1440, "height": 900}
POINT = {"x": 0.5, "y": 0.25, "screen_x": 720, "screen_y": 225, "wide": False}
FIX = dict(POINT, age_ms=80, duration_ms=320)


def synthetic_png():
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    header = struct.pack(">IIBBBBB", 440, 260, 8, 2, 0, 0, 0)
    rows = (b"\0" + b"\0\x80\xff" * 440) * 260
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) +
            chunk(b"IDAT", zlib.compress(rows, level=0)) + chunk(b"IEND", b""))


PNG = synthetic_png()
CROP = dict(ok=True, state="settled", source="current", age_ms=22, mime_type="image/png",
            image_width=440, image_height=260, image_base64=base64.b64encode(PNG).decode(),
            crop_rect=dict(x=500, y=95, width=440, height=260), crosshair_in_crop=dict(x=220, y=130), gaze=POINT)
BUTTON = dict(ok=True, state="found", app_name="示例", bundle_id="local.test", title="确定", role="AXButton",
              frame=dict(x=700, y=200, width=60, height=40))


def message(method, params=None, request_id=1):
    return {"jsonrpc": "2.0", "id": request_id, "method": method, "params": params or {}}


def call(name, args=None):
    return message("tools/call", {"name": name, "arguments": args or {}})


class MCPTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(dir="/tmp", prefix="gazelab-")
        self.addCleanup(directory.cleanup)
        self.path = directory.name + "/test.sock"
        self.env = dict(os.environ, GAZELAB_MCP_SOCKET=self.path)

    def run_server(self, *flags, stdin=""):
        process = subprocess.run([sys.executable, str(SERVER), *flags], input=stdin, text=True,
                                 capture_output=True, timeout=6, env=self.env, check=True)
        self.assertEqual(process.stderr, "")
        return process.stdout

    def exchange(self, *requests):
        raw = "".join((r if isinstance(r, str) else json.dumps(r)) + "\n" for r in requests)
        output = self.run_server(stdin=raw)
        replies = [json.loads(line) for line in output.splitlines()]
        self.assertEqual(len(replies), sum(isinstance(r, str) or "id" in r for r in requests))
        for reply in replies:
            self.assertEqual(reply["jsonrpc"], "2.0")
        return replies

    def mock(self, state="settled", **responses):
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.addCleanup(listener.close)
        listener.bind(self.path)
        listener.listen()
        listener.settimeout(0.1)
        stop = threading.Event()
        self.requests = []
        live = state == "settled"
        active = state != "unavailable"
        status = dict(ok=True, online=True, mcp_enabled=True, tracking_active=active,
                      has_live_gaze=live, version="test", screen=SCREEN)
        focus = dict(ok=True, state=state, tracking_active=active, screen=SCREEN,
                     current=POINT if live else None, recent_fixation=FIX if active else None)

        def respond():
            while not stop.is_set():
                try:
                    client, _ = listener.accept()
                except socket.timeout:
                    continue
                with client, client.makefile("rb") as stream:
                    client.settimeout(1)
                    request = json.loads(stream.readline(4097))
                    self.requests.append(request)
                    result = responses.get(request["op"], status if request["op"] == "status" else focus)
                    client.sendall((json.dumps(result) + "\n").encode())

        worker = threading.Thread(target=respond, daemon=True)
        worker.start()
        self.addCleanup(worker.join, 2)
        self.addCleanup(stop.set)

    def test_handshake_and_tool_schemas(self):
        init, ping, listing = self.exchange(
            message("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}}, 0),
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            message("ping", request_id="pong"), message("tools/list", request_id=2))
        self.assertEqual(init["id"], 0)
        self.assertEqual(init["result"], {"protocolVersion": "2024-11-05", "capabilities": {"tools": {}},
                                          "serverInfo": {"name": "gazelab", "version": "0.1.0"}})
        self.assertEqual((ping["id"], ping["result"]), ("pong", {}))
        tools = listing["result"]["tools"]
        self.assertEqual([t["name"] for t in tools], ["get_gaze_status", "get_gaze_focus",
                                                        "get_gaze_crop", "get_gaze_element"])
        for tool in tools:
            self.assertTrue(tool["annotations"]["readOnlyHint"])
            self.assertEqual(tool["inputSchema"]["type"], "object")
            self.assertFalse(tool["inputSchema"]["additionalProperties"])
            self.assertFalse(tool["inputSchema"].get("required"))
        self.assertEqual(tools[0]["inputSchema"]["properties"], {})
        self.assertEqual(tools[1]["inputSchema"]["properties"],
                         {"lookback_ms": {"type": "integer", "minimum": 200, "maximum": 2000, "default": 1500}})

        crop = tools[2]["inputSchema"]["properties"]
        self.assertEqual({k: v["default"] for k, v in crop.items()},
                         {"width": 440, "height": 260, "crosshair": True, "lookback_ms": 1500})
        self.assertEqual(tools[3]["inputSchema"], tools[1]["inputSchema"])

    def text_reply(self, name):
        reply, = self.exchange(call(name))
        text, = reply["result"]["content"]
        self.assertEqual(text["type"], "text")
        return json.loads(text["text"])

    def test_crop_image_and_metadata(self):
        self.mock(crop=CROP)
        custom = dict(width=800, height=120, lookback_ms=2000, crosshair=False)
        replies = self.exchange(call("get_gaze_crop"), call("get_gaze_crop", custom))
        self.assertGreater(len(PNG), 16384)
        for reply in replies:
            image, text = reply["result"]["content"]
            self.assertEqual((image["type"], image["mimeType"]), ("image", "image/png"))
            self.assertEqual(base64.b64decode(image["data"]), PNG)
            self.assertEqual(text["type"], "text")
            self.assertNotIn("image_base64", text["text"])
            self.assertNotIn(image["data"], text["text"])
            self.assertEqual(json.loads(text["text"])["crosshair_in_crop"], CROP["crosshair_in_crop"])
        self.assertEqual(self.requests, [dict(op="crop", width=440, height=260, lookback_ms=1500, crosshair=True),
                                         dict(op="crop", **custom)])
        self.assertEqual(list(Path(self.path).parent.iterdir()), [Path(self.path)])

    def test_crop_permission_required(self):
        self.mock(crop=dict(ok=False, code="screen_permission_required", error="需要系统录屏权限"))
        data = self.text_reply("get_gaze_crop")
        self.assertTrue(data["online"])
        self.assertEqual(data["code"], "screen_permission_required")
        output = Path(self.path).with_suffix(".png")
        self.assertIn("录屏权限", self.run_server("--save-test-crop", str(output)))
        self.assertFalse(output.exists())

    def test_media_unavailable(self):
        empty = dict(ok=True, state="unavailable")
        self.mock(crop=empty, element=empty)
        for name in ("get_gaze_crop", "get_gaze_element"):
            result = self.text_reply(name)
            self.assertTrue(result["online"] and result["reason"])
            self.assertEqual(result["state"], "unavailable")

    def test_media_offline(self):
        for name in ("get_gaze_crop", "get_gaze_element"):
            self.assertFalse(self.text_reply(name)["online"])
        self.assertIn("离线", self.run_server("--check-element"))

    def test_media_invalid_parameters(self):
        self.mock()
        bad = [call("get_gaze_crop", {key: value})
               for key, values in [("width", [159, 801, True, 440.5]), ("height", [119, 601, "260"]),
                                   ("crosshair", [0, 1, "true", None]), ("path", ["out.png"])]
               for value in values]
        bad += [call(name, {"lookback_ms": ms}) for name in ("get_gaze_crop", "get_gaze_element")
                for ms in (199, 2001, None, False)]
        bad.append(call("get_gaze_element", {"width": 160}))
        self.assertEqual([r["error"]["code"] for r in self.exchange(*bad)], [-32602] * len(bad))
        self.assertEqual(self.requests, [])

    def test_button_and_cli(self):
        self.mock(element=dict(BUTTON, AXValue="禁止", value="禁止"))
        self.assertEqual(self.text_reply("get_gaze_element"), dict(BUTTON, online=True))
        report = self.run_server("--check-element", "--lookback-ms", "200")
        self.assertIn("按钮「确定」", report)
        self.assertNotIn("禁止", report)
        self.assertEqual(json.loads(self.run_server("--check-element", "--json")), dict(BUTTON, online=True))
        self.assertEqual(self.requests, [dict(op="element", lookback_ms=ms) for ms in (1500, 200, 1500)])

    def test_element_sensitive(self):
        self.mock(element=dict(BUTTON, state="blocked_sensitive"))
        self.assertEqual(self.text_reply("get_gaze_element"), dict(ok=True, online=True, state="blocked_sensitive"))
        self.assertIn("拦截", self.run_server("--check-element"))

    def test_element_permission_required(self):
        result = dict(ok=True, state="permission_required", app_name="示例", reason="未授权")
        self.mock(element=result)
        self.assertEqual(self.text_reply("get_gaze_element"), dict(result, online=True))
        self.assertIn("未授权", self.run_server("--check-element"))

    def test_save_test_crop(self):
        self.mock(crop=CROP)
        path = Path(self.path).with_suffix(".png")
        report = self.run_server("--save-test-crop", str(path), "--width", "440", "--height", "260",
                                 "--lookback-ms", "800")
        self.assertIn("已保存", report)
        self.assertEqual(path.read_bytes(), PNG)
        self.assertTrue(path.read_bytes().startswith(b"\x89PNG"))
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.requests, [dict(op="crop", width=440, height=260, lookback_ms=800, crosshair=True)])

    def both(self):
        replies = self.exchange(call("get_gaze_status"), call("get_gaze_focus"))
        data = []
        for reply in replies:
            content, = reply["result"]["content"]
            self.assertEqual(content["type"], "text")
            data.append(json.loads(content["text"]))
        return data

    def test_settled(self):
        self.mock("settled")
        status, focus = self.both()
        self.assertTrue(status["online"] and status["has_live_gaze"] and status["tracking_active"])
        self.assertEqual(status["screen"], SCREEN)
        self.assertEqual(focus["state"], "settled")
        self.assertEqual(focus["current"], POINT)
        self.assertEqual(focus["recent_fixation"], FIX)
        self.exchange(*(call("get_gaze_focus", {"lookback_ms": ms}) for ms in (200, 2000)))
        self.assertEqual(self.requests, [{"op": "status"}] +
                         [{"op": "focus", "lookback_ms": ms} for ms in (1500, 200, 2000)])

    def test_recent_only(self):
        self.mock("recent_only")
        status, focus = self.both()
        self.assertTrue(status["tracking_active"])
        self.assertFalse(status["has_live_gaze"])
        self.assertEqual(focus["state"], "recent_only")
        self.assertIsNone(focus["current"])
        self.assertEqual(focus["recent_fixation"], FIX)

    def test_tracking_disabled(self):
        self.mock("unavailable")
        status, focus = self.both()
        self.assertTrue(status["online"])
        self.assertFalse(status["tracking_active"] or status["has_live_gaze"])
        self.assertEqual(focus["state"], "unavailable")
        self.assertIsNone(focus["current"])
        self.assertIsNone(focus["recent_fixation"])

    def test_offline(self):
        for result in self.both():
            self.assertFalse(result["online"])
            self.assertEqual(result["state"], "unavailable")
            self.assertIsNone(result["current"])
            self.assertIsNone(result["recent_fixation"])
            self.assertIn("本机 MCP", result["message"])

    def test_invalid_requests_and_recovery(self):
        self.mock("settled")
        bad = [call("get_gaze_focus", {"lookback_ms": ms}) for ms in (199, 2001, 500.5, True, "500", None)]
        bad.extend([call("get_gaze_status", {"extra": 1}), call("get_gaze_focus", {"extra": 1}),
                    call("click"), message("tools/call", {"name": "get_gaze_focus", "arguments": []})])
        replies = self.exchange(*bad, "{", message("invalid"), message("ping"))
        self.assertEqual([r["error"]["code"] for r in replies[:-1]], [-32602] * len(bad) + [-32700, -32601])
        self.assertEqual(replies[-1]["result"], {})
        self.assertEqual(self.requests, [])

    def test_check_online(self):
        self.mock("settled")
        report = self.run_server("--check")
        for text in ("在线", "已停稳", "实时注视", "720", "225", "最近 2 秒", "80 毫秒前", "320 毫秒"):
            self.assertIn(text, report)
        data = json.loads(self.run_server("--check", "--lookback-ms", "800", "--json"))
        self.assertEqual(data["current"], POINT)
        self.assertEqual([q["lookback_ms"] for q in self.requests], [2000, 800])

    def test_check_offline(self):
        report = self.run_server("--check")
        self.assertIn("离线", report)
        self.assertIn("本机 MCP", report)
        self.assertFalse(json.loads(self.run_server("--check", "--json"))["online"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
