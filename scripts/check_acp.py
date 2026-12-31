"""Offline regression checks for the Glimmer ACP process.

Run with uv run --no-project scripts/check_acp.py. Only the private build in
the temporary directory talks to this loopback server. No model is loaded.
"""

import json
import queue
import shutil
import signal
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

MODEL = "glimmer-1.5-iq3"
responses = queue.Queue()
requests = queue.Queue()
started = threading.Event()
release = threading.Event()


def frame(reason, text="", calls=None):
    delta = {"content": text}
    if calls is not None:
        delta["tool_calls"] = calls
    value = {"model": MODEL, "choices": [{"finish_reason": reason, "delta": delta}]}
    return "data: " + json.dumps(value) + "\n\ndata: [DONE]\n\n"


def action(name, args, index=0):
    return {
        "index": index,
        "id": f"call-{index}",
        "type": "function",
        "function": {"name": name, "arguments": json.dumps(args)},
    }


class Server(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        requests.put(req)
        reply = responses.get(timeout=5)
        if reply == "stall":
            started.set()
            release.wait(10)
            return
        if isinstance(reply, tuple):
            status, body = reply
        else:
            status, body = 200, reply
        self.send_response(status)
        self.send_header(
            "Content-Type", "text/event-stream" if status == 200 else "application/json"
        )
        self.end_headers()
        self.wfile.write(body.encode())


def build(directory, port):
    root = Path(__file__).resolve().parents[1]
    shutil.copyfile(root / "Package.swift", directory / "Package.swift")
    shutil.copytree(root / "Sources", directory / "Sources")
    shutil.copytree(root / "Tests", directory / "Tests")
    source = directory / "Sources/juni/Mei.swift"
    text = source.read_text()
    default = "http://127.0.0.1:18241"
    assert text.count(default) == 1
    source.write_text(text.replace(default, f"http://127.0.0.1:{port}"))
    toolkit = directory / "Sources/juni/Toolkit.swift"
    text = toolkit.read_text()
    default_home = "storage: URL = FileManager.default.homeDirectoryForCurrentUser"
    assert text.count(default_home) == 1
    toolkit.write_text(
        text.replace(
            default_home,
            "storage: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)",
        )
    )
    subprocess.run(["swift", "build", "-j", "2"], cwd=directory, check=True)
    return directory / ".build/debug/juni"


def test(child, project, lightweight=False, *, changed_files=False):
    def send(**params):
        print(json.dumps({"jsonrpc": "2.0", **params}), file=child.stdin, flush=True)

    def recv():
        return json.loads(child.stdout.readline())

    send(
        id=1,
        method="initialize",
        params={
            "protocolVersion": 1,
            "clientCapabilities": {"session": {"notices": {}}} if lightweight else {},
        },
    )
    assert recv()["result"]["protocolVersion"] == 1
    send(id=2, method="session/new", params={"cwd": str(project), "mcpServers": []})
    sid = recv()["result"]["sessionId"]
    counter = 2

    def prompt(
        label,
        *replies,
        error=None,
        stop="end_turn",
        permissions=(),
        answer=None,
        exact=None,
        notices=0,
    ):
        nonlocal counter
        counter += 1
        for reply in replies:
            responses.put(reply)
        send(
            id=counter,
            method="session/prompt",
            params={"sessionId": sid, "prompt": [{"type": "text", "text": label}]},
        )
        if replies and replies[0] == "stall":
            assert started.wait(5)
            send(method="session/cancel", params={"sessionId": sid})
        seen = []
        pending = list(permissions)
        output = ""
        while True:
            msg = recv()
            if msg.get("id") == counter:
                break
            if msg["method"] == "session/request_permission":
                assert pending, msg
                allowed = pending.pop(0)
                if isinstance(allowed, str) and allowed != "cancel":
                    assert allowed in msg["params"]["toolCall"]["title"], msg
                if allowed == "cancel":
                    send(method="session/cancel", params={"sessionId": sid})
                    continue
                send(
                    id=msg["id"],
                    result={
                        "outcome": {
                            "outcome": "selected",
                            "optionId": "allow" if allowed else "deny",
                        }
                    },
                )
            else:
                update = msg["params"]["update"]
                if update["sessionUpdate"] == "notice":
                    assert msg["params"]["sessionId"] == sid
                    assert update["severity"] == "warning"
                    assert "left older turns out" in update["title"]
                    seen.append(update)
                if update["sessionUpdate"] == "agent_message_chunk":
                    output += update["content"]["text"]
        if replies and replies[0] == "stall":
            release.set()
        assert not pending and responses.empty(), msg
        if error:
            message = msg["error"]["message"]
            assert error in message, msg
            if label.strip().split()[0] == "/juni":
                assert "127.0.0.1" not in message and "Mei" not in message, msg
            if label == "server busy":
                assert "127.0.0.1:18241" in message, msg
        else:
            assert msg["result"]["stopReason"] == stop, msg
        assert len(seen) == notices, seen
        if exact is not None:
            assert output == exact, output
        if answer:
            assert answer in output, output
        turns = [requests.get(timeout=1) for _ in replies]
        assert requests.empty()
        assert all(
            t["model"] == MODEL and (lightweight or len(t["tools"]) in (5, 25))
            for t in turns
        )
        print("PASS", label, flush=True)
        return turns

    def call(tool, **args):
        return frame("tool_calls", calls=[action(tool, args)])

    def restored_pins():
        nonlocal sid, counter

        def fresh():
            nonlocal sid, counter
            counter += 1
            send(
                id=counter,
                method="session/new",
                params={"cwd": str(project), "mcpServers": []},
            )
            sid = recv()["result"]["sessionId"]

        fresh()
        prompt(
            "save the chosen room",
            call("remember", key="room", text="Oak-8871"),
            ok,
            permissions=[True],
        )
        prompt("/juni save rooms", answer="Saved")
        assert list((project / ".local/share/juni/checkpoints").glob("*/rooms.json"))
        fresh()
        prompt("/juni resume rooms", answer="room = Oak-8871")
        before, after = prompt(
            "replace the choice",
            call("remember", key="room", text="Elm-5541"),
            ok,
            permissions=[True],
        )
        assert json.dumps(before["messages"]).count("Oak-8871") == 1
        assert "Oak-8871" not in json.dumps(after["messages"])
        assert "room = Elm-5541" in json.dumps(after["messages"])
        _, removed = prompt("unpin", call("forget", key="room"), ok, permissions=[True])
        assert "room = Elm-5541" not in json.dumps(removed["messages"])
        prompt("/juni inspect rooms", answer="room = Oak-8871")
        prompt("/juni remove rooms", answer="Removed")

    def reduction():
        nonlocal sid, counter
        counter += 1
        send(
            id=counter,
            method="session/new",
            params={"cwd": str(project), "mcpServers": []},
        )
        sid = recv()["result"]["sessionId"]
        marker = "Archive-0123 " * 64
        (project / "archive.txt").write_text(marker)
        initial = prompt(
            "read the archive",
            call("read_file", path="archive.txt"),
            ok,
            permissions=[True],
        )
        assert marker in initial[-1]["messages"][-1]["content"]
        overflow = (400, json.dumps({"error": {"code": "context_length_exceeded"}}))
        masked = prompt("follow-up", overflow, frame("stop", "1234"), exact="1234")
        assert marker in str(masked[0]["messages"])
        assert marker not in str(masked[1]["messages"])
        assert "Historical output omitted" in str(masked[1]["messages"])
        assert len(masked[0]["messages"]) == len(masked[1]["messages"])
        prompt(
            "/juni context",
            answer="Large results left out of the model context this session: 1",
        )
        prompt("another follow-up", ok)
        turns = prompt(
            "context reduction",
            overflow,
            overflow,
            frame("stop", "3901"),
            exact="3901",
            notices=int(lightweight),
        )
        assert (
            len(turns[2]["messages"])
            < len(turns[1]["messages"])
            < len(turns[0]["messages"])
        )
        for command in ("/juni context", "/juni status"):
            prompt(command, answer="Reductions this session: 2")

    ok = frame("stop", "ready")
    if changed_files:
        if lightweight:
            prompt(
                "find documents",
                call("tool_search", query="documents"),
                ok,
                permissions=[True],
            )
        folder = project / "notes"
        folder.mkdir(exist_ok=True)
        file = folder / "rate.txt"
        path = "notes/rate.txt"
        read = call("read_file", path=path)
        write = call("write_file", path=path, content="updated")
        for mode in ("scan", "write"):
            file.write_text("Rate 807")
            prompt("read rate", read, ok, permissions=[True])
            file.write_text("Rate 912")
            if mode == "scan":
                changed = prompt(
                    "scan changed document",
                    call("documents", path="notes", query="rate"),
                    ok,
                    permissions=[True],
                )
                assert "Changed since previous check: notes/rate.txt" in json.dumps(
                    changed[-1]
                )
            else:
                failed = prompt(
                    "replace revised text",
                    write,
                    ok,
                    permissions=["replace if unchanged"],
                )
                assert "File changed" in json.dumps(failed[-1]["messages"][-1])
            assert file.read_text() == "Rate 912"
            file.write_text("Rate 807")
            blocked = prompt(
                "attempt stale replacement", write, ok, permissions=["create only"]
            )
            assert "Cannot create file" in json.dumps(blocked[-1]["messages"][-1])
            assert file.read_text() == "Rate 807"
            prompt("read current text", read, ok, permissions=[True])
            prompt(
                "replace current text", write, ok, permissions=["replace if unchanged"]
            )
            assert file.read_text() == "updated"
        print("verified approval titles and on-disk contents", lightweight, flush=True)
        return

    if lightweight:

        def names(req):
            return [t["function"]["name"] for t in req["tools"]]

        lookup = frame("tool_calls", calls=[action("tool_search", {"query": "repl"})])
        calc = frame("tool_calls", calls=[action("repl", {"code": "4+5"})])
        base = ["list_files", "read_file", "write_file", "tool_search"]
        denied = prompt("declined search", lookup, ok, permissions=[False])
        assert all(names(t) == base for t in denied)
        turns = prompt("discover without execution", lookup, ok, permissions=[True])
        assert names(turns[0]) == base and "repl" in names(turns[1])
        turns = prompt("retain and ask again", calc, ok, permissions=[False])
        assert "repl" in names(turns[0])
        assert "denied" in str(turns[1]["messages"][-1]).lower()
        send(
            id=20, method="session/new", params={"cwd": str(project), "mcpServers": []}
        )
        sid = recv()["result"]["sessionId"]
        fresh = prompt("fresh session", calc, ok)
        assert all(names(t) == base for t in fresh)

        (project / "east.txt").write_text("East-471")
        (project / "west.txt").write_text("West-926")
        found = prompt(
            "discover delegation",
            call("tool_search", query="spawn"),
            call("tool_search", query="ask"),
            call("tool_search", query="send"),
            ok,
            permissions=[True] * 3,
        )
        assert {"spawn", "ask", "send"} <= set(names(found[-1]))
        team = prompt(
            "two helpers with separate file scopes",
            call("spawn", name="east", path="east.txt", task="read"),
            call("read_file", path="east.txt"),
            frame("stop", "East-471"),
            call("spawn", name="west", path="west.txt", task="read"),
            call("read_file", path="east.txt"),
            call("read_file", path="west.txt"),
            frame("stop", "West-926"),
            ok,
            permissions=[True] * 4,
        )
        for t in team[1:3] + team[4:7]:
            assert set(names(t)) == {
                "read_file",
                "read_pdf",
                "discover",
                "send",
                "wait",
            }
        assert "delegated scope" in json.dumps(team[5])
        assert "East-471" not in json.dumps(team[4:7])
        assert all(value in json.dumps(team[-1]) for value in ("East-471", "West-926"))

        (project / "west.txt").write_text("West-814")
        west = prompt(
            "recheck revised file while sibling message waits",
            call("send", to="east", message="Private-357"),
            call("ask", to="west", message="verify again"),
            call("read_file", path="west.txt"),
            frame("stop", "West-814"),
            ok,
            permissions=[True] * 3,
        )
        assert "Private-357" not in json.dumps(west[2:4])
        assert "West-814" in json.dumps(west[3]["messages"][-1])
        reply = json.dumps(west[-1]["messages"][-1])
        assert "reply to #" in reply and "West-814" in reply
        east = prompt(
            "deliver queued message only to its recipient",
            call("ask", to="east", message="verify again"),
            call("read_file", path="east.txt"),
            frame("stop", "East-471"),
            ok,
            permissions=[True] * 2,
        )
        assert "Private-357" in json.dumps(east[1])
        assert "West-814" not in json.dumps(east[1:3])
        reduction()
        return
    prompt("  /juni status  ", answer="No entries for this project.")
    prompt("/juni\tusage", answer='"requests":0')
    prompt("/juni", error="Use /juni")
    prompt("/juni remove\nexample", error="one line")
    prompt("/juniper is a plant", ok, answer="ready")
    empty = frame("stop")
    recovered = prompt("recover from empty", empty, ok, answer="ready")
    assert len(recovered[1]["messages"]) == len(recovered[0]["messages"]) + 1
    prompt("two empty replies", empty, empty, error="without visible text")
    prompt("limit", frame("length"), error="reply limit")
    prompt(
        "partial",
        frame("length", "partial answer"),
        stop="max_tokens",
        answer="partial answer",
    )
    prompt("bad identity", ok.replace(MODEL, "wrong"), error="Unexpected Mei frame")
    prompt("dropped stream", ok.split("data: [DONE]")[0], error="disconnected")
    prompt("missing reason", "data: [DONE]\n\n", error="Missing finish reason")
    prompt("unsupported finish", frame("invalid"), error="Unexpected finish reason")
    prompt("server busy", (503, "busy"), error="HTTP 503")
    prompt("cancel during inference", "stall", stop="cancelled")
    prompt("after cancellation", ok, answer="ready")
    write = action("write_file", {"path": "file.txt", "content": "new"})
    prompt("inconsistent action", frame("stop", calls=[write]), error="tool fragments")
    prompt("missing calls", frame("tool_calls"), error="Missing tool calls")
    prompt(
        "denied batch",
        frame("tool_calls", calls=[write, {**write, "index": 1, "id": "another"}]),
        ok,
        permissions=[False],
    )
    assert not (project / "file.txt").exists()
    turns = prompt(
        "no repeated writes",
        frame("tool_calls", calls=[write]),
        empty,
        ok,
        permissions=[True],
    )
    assert (project / "file.txt").read_text() == "new"
    assert sum(m["role"] == "tool" for m in turns[-1]["messages"][-2:]) == 1
    second = action("write_file", {"path": "another.txt", "content": "saved"})
    prompt(
        "lost connection after save",
        frame("tool_calls", calls=[second]),
        (503, "offline"),
        permissions=[True],
        error="Already saved another.txt",
    )
    assert (project / "another.txt").read_text() == "saved"
    prompt("new turn after save", ok, answer="ready")

    (project / "private.txt").write_text("PRIVATE-778")
    cluster = prompt(
        "scoped delegation",
        call("spawn", name="a", path="file.txt", task="read"),
        call("read_file", path="private.txt"),
        call("read_file", path="file.txt"),
        frame("stop", "file says new"),
        ok,
        permissions=[True, True],
    )
    assert [len(t["tools"]) for t in cluster] == [25, 5, 5, 5, 25]
    assert "PRIVATE-778" not in json.dumps(cluster)
    assert "delegated scope" in json.dumps(cluster[2])
    assert "file says new" in json.dumps(cluster[-1])
    assert "another.txt" not in json.dumps(cluster[1])
    prompt(
        "cancel a child approval",
        call("spawn", name="b", path="file.txt", task="read"),
        call("read_file", path="file.txt"),
        permissions=[True, "cancel"],
        stop="cancelled",
    )
    follow = prompt("check cancelled child", call("discover"), ok, permissions=[True])
    assert "b (interrupted)" in json.dumps(follow[-1])
    queued = prompt(
        "queue follow-up",
        call("send", to="a", message="confirm revision"),
        ok,
        permissions=[True],
    )
    assert "Queued message" in json.dumps(queued[-1])
    (project / "file.txt").write_text("revised")
    conversation = prompt(
        "recheck a changed file",
        call("ask", to="a", message="What is current?"),
        call("read_file", path="file.txt"),
        frame("stop", "now revised"),
        ok,
        permissions=[True, True],
    )
    assert "confirm revision" in json.dumps(conversation[1])
    assert "revised" in json.dumps(conversation[2]["messages"][-1])
    assert "reply to #" in json.dumps(conversation[-1]["messages"][-1])
    blocked = prompt(
        "deny the child and prevent a parent retry",
        call("ask", to="a", message="Read again"),
        call("read_file", path="file.txt"),
        frame("stop", "no access"),
        call("read_file", path="file.txt"),
        ok,
        permissions=[True, False],
    )
    assert "already denied" in json.dumps(blocked[-1]["messages"][-1])
    prompt(
        "plan requires evidence",
        call("plan", objective="Compare", steps="Read"),
        call("progress", action="finish", note="trust me"),
        ok,
        permissions=[True, True],
        answer="unfinished work",
    )
    planned = prompt(
        "finish after reading",
        call("read_file", path="file.txt"),
        call("progress", action="finish", note="checked"),
        ok,
        permissions=[True, True],
    )
    assert "observed" in json.dumps(planned[-1]["messages"][-1])
    reduction()
    restored_pins()


def headless(binary, project):
    for allowed, flags in [(False, ["--full-tools"]), (True, [])]:
        responses.put(
            frame(
                "tool_calls",
                calls=[
                    action("write_file", {"path": "approved.txt", "content": "safe"})
                ],
            )
        )
        responses.put(frame("stop", "ready"))
        with subprocess.Popen(
            [binary, "work", *flags, project, "test"],
            stdin=-1,
            stdout=-1,
            text=True,
            cwd=project,
        ) as client:
            for line in client.stdout:
                event = json.loads(line)
                if "permission" in event:
                    token = event["permission"] if allowed else "wrong-id"
                    print(json.dumps({"allow": token}), file=client.stdin, flush=True)
            assert client.wait(timeout=5) == 0
            assert event["stopReason"] == "end_turn" and event["requests"] == 2
        assert (project / "approved.txt").exists() == allowed
        assert requests.qsize() == 2 and responses.empty()
        for _ in range(2):
            assert len(requests.get_nowait()["tools"]) == (25 if flags else 4)
    print("PASS one-use headless permissions")


def main():
    signal.alarm(180)
    with (
        tempfile.TemporaryDirectory() as tmp,
        ThreadingHTTPServer(("127.0.0.1", 0), Server) as server,
    ):
        directory = Path(tmp)
        binary = build(directory, server.server_port)
        project = directory / "project"
        project.mkdir()
        threading.Thread(target=server.serve_forever, daemon=True).start()
        for lightweight in (True, False):
            isolated = directory / ("guard-light" if lightweight else "guard-full")
            isolated.mkdir()
            flags = [] if lightweight else ["--full-tools"]
            with subprocess.Popen(
                [binary, "acp", "--glimmer-tools", *flags],
                cwd=isolated,
                stdin=-1,
                stdout=-1,
                text=True,
            ) as guard:
                try:
                    test(guard, isolated, lightweight, changed_files=True)
                finally:
                    guard.stdin.close()
                    guard.wait(timeout=10)
        with subprocess.Popen(
            [binary, "acp", "--glimmer-tools"],
            cwd=project,
            stdin=-1,
            stdout=-1,
            text=True,
        ) as small:
            try:
                test(small, project, lightweight=True)
            finally:
                small.stdin.close()
                small.wait(timeout=10)
        with subprocess.Popen(
            [binary, "acp", "--glimmer-tools", "--full-tools"],
            cwd=project,
            stdin=-1,
            stdout=-1,
            text=True,
        ) as child:
            try:
                test(child, project)
                headless(binary, project)
            finally:
                release.set()
                child.stdin.close()
                child.wait(timeout=10)
                server.shutdown()


if __name__ == "__main__":
    main()
