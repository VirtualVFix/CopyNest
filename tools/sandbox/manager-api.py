"""Start, inspect, or message the manager through its local Codex app-server."""
import argparse
import asyncio
import json
from pathlib import Path

import websockets

STATE = Path.home() / ".codex"
THREAD = STATE / "copynest-manager.id"
WORK = "/workspace/CopyNest/.copynest-sandbox"


async def run(args):
    async with websockets.unix_connect(str(STATE / "copynest.sock"), max_size=32 * 1024**2) as ws:
        sequence = 0

        async def call(method, params):
            nonlocal sequence
            sequence += 1
            await ws.send(json.dumps(dict(id=sequence, method=method, params=params)))
            while True:
                message = json.loads(await asyncio.wait_for(ws.recv(), timeout=60))
                if message.get("id") != sequence or "method" in message:
                    continue
                if "error" in message:
                    raise RuntimeError(message["error"])
                return message["result"]

        await call("initialize", {"clientInfo": {"name": "copynest_monitor", "version": "1"}})
        await ws.send(json.dumps({"method": "initialized", "params": {}}))
        if args.action == "init" and not THREAD.exists():
            started = await call("thread/start", {
                "model": "gpt-6.2-astra", "cwd": WORK, "approvalPolicy": "never",
                "sandbox": "danger-full-access", "config": {"model_reasoning_effort": "medium"},
            })
            tid = started["thread"]["id"]
            THREAD.write_text(tid)
            await call("thread/name/set", {"threadId": tid, "name": "manager"})
        else:
            tid = THREAD.read_text().strip()
        if args.action == "init":
            print(tid)
            return
        if args.action == "status":
            reply = await call("thread/read", {"threadId": tid, "includeTurns": True})
            thread = reply["thread"]
            turns = thread.get("turns", [])
            print(thread["id"], thread.get("status"), len(turns))
            if turns:
                print(turns[-1].get("status"))
                for item in reversed(turns[-1].get("items", [])):
                    if item.get("type") == "agentMessage":
                        print(item.get("text", "")[-2500:])
                        break
            return
        prompt = Path("/opt/copynest/manager.md").read_text() if args.action == "delegate" else args.message
        if not prompt:
            raise ValueError("Provide the manager message")
        if args.action == "send":
            history = await call("thread/read", {"threadId": tid, "includeTurns": True})
            turns = history["thread"].get("turns", [])
            if turns and turns[-1]["status"] == "inProgress":
                result = await call("turn/steer", {"threadId": tid, "expectedTurnId": turns[-1]["id"],
                                                 "input": [{"type": "text", "text": prompt}]})
                print(tid, result["turnId"])
                return
        await call("thread/resume", {"threadId": tid, "cwd": WORK,
                                    "approvalPolicy": "never", "sandbox": "danger-full-access"})
        result = await call("turn/start", {"threadId": tid, "effort": "medium",
                                          "input": [{"type": "text", "text": prompt}]})
        print(tid, result["turn"]["id"], result["turn"]["status"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["init", "status", "delegate", "send"])
    parser.add_argument("message", nargs="?")
    asyncio.run(run(parser.parse_args()))
