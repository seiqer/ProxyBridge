#!/usr/bin/env python3
"""Exercise the real process resolver from an ad-hoc signed App Sandbox, without a tunnel."""
import ctypes
from pathlib import Path
import os
import plistlib
import select
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def source(flavor):
    # Send only this process's own token. Stay alive until the observer finishes.
    system = ctypes.CDLL(None)
    port = ctypes.c_uint.in_dll(system, "mach_task_self_").value
    token = (ctypes.c_uint32 * 8)()
    count = ctypes.c_uint(len(token))
    if system.task_info(port, flavor, token, ctypes.byref(count)) != 0 or count.value != len(token):
        raise RuntimeError("task_info(TASK_AUDIT_TOKEN) failed")
    print(os.getpid(), bytes(token).hex(), flush=True)
    sys.stdin.buffer.read(1)


def build(tmp):
    app = tmp / "PBResolverProbe.app"
    contents = app / "Contents"
    observer = contents / "MacOS" / "PBResolverProbe"
    observer.parent.mkdir(parents=True)
    (contents / "Resources").mkdir()
    shutil.copy(HERE / "pbtest.pbprofile", contents / "Resources")
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.example.ProxyBridge.ResolverProbe",
        "CFBundleExecutable": observer.name, "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
    }))
    ext = HERE.parent / "ProxyBridge" / "extension"
    files = sorted(path for path in ext.glob("*.swift") if path.name != "main.swift")
    gui = ext.parent / "ProxyBridge"
    files.extend(gui / name for name in ("RuleManager.swift", "DefaultProxy.swift", "CLIProfile.swift", "ProxyChain.swift"))
    subprocess.run(["swiftc", "-suppress-warnings", *files, HERE / "ResolverProbe.swift", "-o", observer], check=True)
    entitlements = tmp / "probe.entitlements"
    entitlements.write_bytes(plistlib.dumps({"com.apple.security.app-sandbox": True}))
    subprocess.run(["codesign", "--force", "--sign", "-", "--entitlements", entitlements, app], check=True)
    subprocess.run(["codesign", "--verify", "--strict", app], check=True)
    return observer


def read_line(proc):
    if not select.select([proc.stdout], [], [], 10)[0]:
        raise RuntimeError("child process did not respond")
    line = proc.stdout.readline().decode().strip()
    if not line or line.startswith("FAIL"):
        raise RuntimeError(line or "child process closed its pipe early")
    return line


def test(observer, command, depth, proxy_port):
    # The observer is a sibling of the test tree, never a child of the observed process.
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        pid, token = read_line(proc).split()
        args = [observer, pid, str(depth), str(proxy_port)]
        with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as probe:
            probe.stdin.write(bytes.fromhex(token))
            probe.stdin.flush()
            print(read_line(probe))
            proc.stdin.close()
            if proc.wait(timeout=10) != 0:
                raise RuntimeError("source process failed")
            output, _ = probe.communicate(b"\x01", timeout=10)
            if probe.returncode != 0:
                raise RuntimeError(output.decode() or "probe failed after source exited")


def main():
    flavor = subprocess.check_output(["swift", "-e", "import Foundation; print(TASK_AUDIT_TOKEN)"], text=True).strip()
    leaf = [sys.executable, Path(__file__).resolve(), "--source", flavor]
    with tempfile.TemporaryDirectory(prefix="pb-sandbox-") as directory:
        tmp = Path(directory)
        observer = build(tmp)
        root, middle, stalled = tmp / "pbtree", tmp / "pb-middle", tmp / "pbtree-stalled"
        subprocess.run(["swiftc", HERE / "pbtree.swift", "-o", root], check=True)
        shutil.copy(root, middle)
        shutil.copy(root, stalled)
        for prefix, port in [([], 0), ([root], 1080), ([root, middle], 1080), ([stalled], 1082)]:
            test(observer, prefix + leaf, len(prefix), port)
    print("App Sandbox process lookup: ALL PASS")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--source"]:
        source(int(sys.argv[2]))
    else:
        main()
