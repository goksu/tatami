import fcntl
import json
import os
import socket
import sys
from pathlib import Path


def request(command):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(2)
        client.connect(f"/tmp/tatami-{os.getuid()}.sock")
        client.sendall(command.encode("ascii"))
        with client.makefile("rb") as stream:
            reply = stream.read()
    if not reply or reply.startswith(b"error:"):
        raise RuntimeError(reply.decode() or "Tatami disconnected")
    if command.startswith("query "):
        return json.loads(reply)


def snap(side, history):
    monitors = request("query monitors --json")["monitors"]
    windows = request("query windows --json")["windows"]
    active = {str(w["id"]) for w in windows}
    for key in history.keys() - active:
        del history[key]
    window = next((w for w in windows if w["focused"]), None)
    if not window:
        return
    if window["fullscreen"] or window["minimized"] or window["mode"] in ("tab", "ignored"):
        return
    monitor = next((m for m in monitors if m["workspace"] == window["workspace"]), None)
    if not monitor or not monitor["focused"]:
        return
    key = str(window["id"])
    here = [window["pid"], side, monitor["display"], window["frame"]]
    if len(monitors) > 1 and history.get(key) == here and window["zoom"] == "none":
        if request("query focus --json")["window"] != window["id"]:
            return
        direction = "prev" if side == "left" else "next"
        request(f"send-monitor {direction} --follow")
        side = "right" if side == "left" else "left"
        monitor = monitors[(monitor["index"] - 1 + (1 if direction == "next" else -1)) % len(monitors)]
        current = request(f"query window {key} --json")
        if current["workspace"] != monitor["workspace"] or not current["focused"]:
            return
    x = "0" if side == "left" else "0.5"
    request(f"float {key} --bounds {x},0,0.5,1")
    result = request(f"query window {key} --json")
    history[key] = [window["pid"], side, monitor["display"], result["frame"]]


if __name__ == "__main__":
    side = sys.argv[1]
    if side not in ("left", "right"):
        raise SystemExit("expected left or right")
    cache = Path.home() / "Library/Caches/tatami"
    cache.mkdir(mode=0o700, exist_ok=True)
    with (cache / "snap.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        path = cache / "snap.json"
        history = json.loads(path.read_text()) if path.exists() else {}
        snap(side, history)
        tmp = path.with_suffix(".new")
        tmp.write_text(json.dumps(history))
        tmp.replace(path)
