#!/usr/bin/env python3
"""Exercise the installed CLI and system extension with dedicated tree rules and local SOCKS servers."""
import argparse
import asyncio
from contextlib import AsyncExitStack
import json
from pathlib import Path
import plistlib
import signal
import tempfile

import pbtest
import servers


def profile(ports):
    # Never import the general curl/nc rules or use a configured upstream proxy.
    fixture = json.loads(Path(pbtest.HERE, "pbtest.pbprofile").read_text())
    names = {"pbtree": "socks1080", "pbtree-stalled": "socks1082"}
    rules = [r for r in fixture["proxyRules"] if r["processNames"] in names]
    if sorted(r["processNames"] for r in rules) != sorted(names):
        raise ValueError("Expected both tree rules")
    proxies = []
    for rule in rules:
        if not (rule.get("includeChildren") and rule.get("includeLocalhost") and
                rule.get("protocol") == "TCP" and rule.get("targetHosts") == "localhost"):
            raise ValueError("Expected a loopback TCP tree rule")
        # Use numeric addresses so the CLI does not need DNS or warn about hostname rules.
        rule["targetHosts"] = "127.0.0.1;::1"
        proxy = names[rule["processNames"]]
        proxies.append(dict(id=rule["action"], type="socks5", host="127.0.0.1",
                            port=ports[proxy], sendDomain=False))
    return dict(name="PBTree", dnsEnabled=False, proxyConfigs=proxies, proxyRules=rules)


async def monitor(stream, ready, evidence):
    stopped = False
    async for raw in stream:
        line = raw.decode(errors="replace").strip()
        # Only keep facts about this test, never unrelated destinations and process names.
        if "rules before starting the tunnel" in line and "Preloaded " in line:
            evidence.add("preloaded")
        if "ancestor=pbhealth[" in line and "action=test " in line:
            for proto in ("TCP", "UDP"):
                if f"] {proto} " in line:
                    evidence.add(proto)
        # Drop unrelated traffic logs.
        if not line.startswith("[") or "ancestor=pbtree" in line:
            print(line, flush=True)
        if line.startswith("Redirecting traffic."):
            ready.set()
        if line == "Rules cleared, tunnel stopped.":
            stopped = True
    return stopped


async def run_cli(executable, data, extra=None):
    proc = await asyncio.create_subprocess_exec(
        executable, "--cli", "--profile", "-", "--verbose", "3",
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
    ready = asyncio.Event()
    evidence = set()
    output = asyncio.create_task(monitor(proc.stdout, ready, evidence))
    started = asyncio.create_task(ready.wait())
    try:
        proc.stdin.write(json.dumps(data).encode())
        proc.stdin.close()
        await asyncio.wait((started, output), timeout=310, return_when=asyncio.FIRST_COMPLETED)
        if not ready.is_set() or output.done():
            raise SystemExit("The CLI did not activate the test profile.")
        await asyncio.to_thread(pbtest.tree)
        if extra:
            await extra()
        await asyncio.sleep(1.1)  # allow one last CLI log poll
        if proc.returncode is not None:
            raise SystemExit("The CLI exited during the test.")
    finally:
        started.cancel()
        if proc.returncode is None:
            proc.send_signal(signal.SIGINT)
            try:
                await asyncio.wait_for(proc.wait(), timeout=12)
            except asyncio.TimeoutError:
                proc.kill()
                await proc.wait()
        stopped = await output
    if not stopped:
        raise SystemExit("The CLI did not confirm clearing its rules and stopping the tunnel.")
    if extra:
        for key in ("preloaded", "TCP", "UDP"):
            pbtest.check(f"provider evidence: {key}", key in evidence, key)
    passed = sum(ok for _, ok, _ in pbtest.results)
    print(f"{passed}/{len(pbtest.results)} passed")
    expected = 19 if extra else 8
    return 0 if proc.returncode == 0 and passed == len(pbtest.results) == expected else 1


async def main(args):
    contents = Path("/Applications/ProxyBridge.app/Contents")
    info = contents / "Info.plist"
    if not info.is_file() or plistlib.loads(info.read_bytes()).get("CFBundleIdentifier") != pbtest.APP_ID:
        raise SystemExit("Install the app and set PB_APP_ID to its bundle ID first.")
    async with AsyncExitStack() as stack:
        pbtest.WORK = stack.enter_context(tempfile.TemporaryDirectory(prefix="pb-tree-"))
        pbtest.LOG = servers.LOG = str(Path(pbtest.WORK, "events.log"))
        ports = {}
        for name in ("socks1080", "socks1082"):
            def accept(reader, writer, label=name):
                return servers.socks_client(label, False, label == "socks1082", reader, writer)

            server = await stack.enter_async_context(await asyncio.start_server(accept, "127.0.0.1", 0))
            ports[name] = server.sockets[0].getsockname()[1]
        data = profile(ports)
        data["dnsEnabled"] = args.dns_enabled
        extra = None
        if args.resilience:
            from tree_resilience import prepare
            extra = await prepare(data, stack)
        return await run_cli(contents / "MacOS/ProxyBridge", data, extra)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dns-enabled", action="store_true", help="Use only when the app's DNS proxy is already enabled")
    parser.add_argument("--resilience", action="store_true", help="Also check interruptions, recovery, UDP and a TCP burst")
    raise SystemExit(asyncio.run(main(parser.parse_args())))
