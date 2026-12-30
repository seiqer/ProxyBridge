"""Additional signed tree_cli checks. All servers bind to loopback, with dummy credentials."""
import asyncio
from pathlib import Path
import shutil
import sys
import time

import pbtest
import servers


TCP = """
import concurrent.futures, socket, sys
def fetch(index):
    try:
        with socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=5) as s:
            return s.recv(1) == b"!"
    except OSError:
        return False
with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
    print(sum(pool.map(fetch, range(int(sys.argv[3])))))
"""

UDP = """
import secrets, socket, sys
host = sys.argv[1]
with socket.socket(socket.AF_INET6 if ':' in host else socket.AF_INET, socket.SOCK_DGRAM) as s:
    s.settimeout(4)
    data = b'pb-udp-' + secrets.token_bytes(16)
    s.connect((host,443))
    s.send(data)
    print(int(s.recv(256) == b'reply-' + data))
"""


async def prepare(profile, stack):
    root = Path(pbtest.WORK) / "pbhealth"
    state = {"mode": "ok", "delivered": 0}

    async def destination(reader, writer):
        state["delivered"] += 1
        writer.write(b"!")
        await writer.drain()
        writer.close()

    async def proxy(reader, writer):
        if state["mode"] == "reset":
            await reader.read(4)
            servers.ev("reset", proxy="test")
            writer.transport.abort()
        else:
            await servers.socks_client("test", True, False, reader, writer, echo_only=True)

    async def listen(handler, port=0):
        return await stack.enter_async_context(await asyncio.start_server(handler, "127.0.0.1", port))

    listener = await listen(destination)
    port = listener.sockets[0].getsockname()[1]
    upstream = await listen(proxy)
    proxy_port = upstream.sockets[0].getsockname()[1]
    profile["proxyConfigs"].append(dict(id="test", type="socks5", host="127.0.0.1", port=proxy_port,
                                        username=servers.USER, password=servers.PASS, sendDomain=False))
    profile["proxyRules"].append(dict(processNames=str(root.resolve()), protocol="BOTH", targetHosts="*",
                                     targetPorts="*", includeChildren=True, includeLocalhost=True,
                                     enabled=True, action="test"))

    async def run(*args):
        proc = await asyncio.create_subprocess_exec(*args, stdout=asyncio.subprocess.PIPE,
                                                    stderr=asyncio.subprocess.DEVNULL)
        try:
            out, _ = await asyncio.wait_for(proc.communicate(), timeout=15)
            return int(out) if proc.returncode == 0 and out.strip().isdigit() else -1
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()

    async def tcp(label, mode="ok", count=1, sibling=False):
        state["mode"] = mode
        start = time.time()
        before = state["delivered"]
        prefix = [] if sibling else [root]
        received = await run(*prefix, sys.executable, "-B", "-c", TCP, "127.0.0.1", str(port), str(count))
        events = pbtest.events(start - 0.001)
        delivered = state["delivered"] - before
        forwarded = len(pbtest.hits(events, "connect", "test", port))
        expected = count if mode == "ok" or sibling else 0
        ok = received == delivered == expected and forwarded == (0 if sibling else expected)
        if mode == "reset" and not sibling:
            ok = ok and len(pbtest.hits(events, "reset", "test")) == count
        pbtest.check(label, ok, f"client={received} target={delivered} SOCKS5={forwarded}")

    async def exercise():
        # Reuse the launcher built by pbtest.tree. Keep the same proxy and target
        # addresses throughout, including while the SOCKS listener is offline.
        shutil.copy2(root.with_name("pbtree"), root)
        await tcp("authenticated SOCKS5")
        await tcp("greeting reset blocks descendants", "reset")
        upstream.close()
        await upstream.wait_closed()
        await tcp("offline proxy blocks descendants", "offline")
        await tcp("sibling remains direct while offline", "offline", sibling=True)
        await listen(proxy, proxy_port)
        await tcp("same proxy recovers")
        await tcp("120 TCP connections", count=120)
        for host in ("192.0.2.91", "2001:db8::91"):
            start = time.time()
            got = await run(root, sys.executable, "-B", "-c", UDP, host)
            hits = pbtest.hits(pbtest.events(start - 0.001), "udp_pkt", "test", 443)
            ok = got == 1 and [e["dest"] for e in hits] == [host]
            pbtest.check(f"UDP echo {host}", ok, f"client={got} relay={len(hits)}")

    return exercise
