# ProxyBridge macOS tests

Regression tests for the macOS app and system extension. They found the UDP association leak, the proxy
reply parsing bugs and the BLOCK-without-proxy bug, so run them before every release.

The first three checks can run without a developer certificate or a running extension.

| | needs | time |
|---|---|---|
| **Logic tests** (`logic/run.sh`) | the Xcode command line tools | seconds |
| **Sandbox process lookup** (`sandbox_probe.py`) | Python 3, Swift and local ad hoc signing | seconds |
| **Fork build checks** (`test_local_build.py`) | Python 3, optional Swift 6.2+ and macOS SDK | seconds to minutes |
| **Signed loopback test** (`tree_cli.py`) | Python 3.9+, installed app, user approval for the extension and network configuration | seconds after approval |
| **End-to-end tests** (`pbtest.py`) | the app installed, the system extension approved, the test profile imported, internet | about 5 minutes (+2.5 with `--slow`) |

The end-to-end tests cannot run on a GitHub-hosted runner: macOS asks a person to approve the system extension
and the network configuration. Run them locally, or on a dedicated Mac where both are already approved.

## Logic tests

```
./logic/run.sh
```

The tests compile the app and extension logic directly. They cover matching, DNS mapping, UDP endpoints,
profiles and rule messages, proxy chains, failure handling, log filters, diagnostics and the CLI.
`udpendpoint_tests.swift` checks both the initial flow endpoint and the SOCKS5 UDP relay reply.
It covers wildcard bind addresses, local vs remote loopback relays, domain names and malformed replies.
`processtree_tests.swift` varies a simulated process table during matching. `processresolver_tests.swift`
checks live audit tokens and parent links, then runs the same test program under two different parents.
No tunnel, proxy settings or network access are needed.

`language_tests.swift` uses the app's English and Simplified Chinese tables and an isolated
preferences suite. It checks system language selection, explicit overrides, restoration, formatted
messages and stable rule values. To check the GUI, open Proxy Rules and Proxy Settings, then
switch **Settings → Language** between **English**, **简体中文** and **Follow System**. Check the
open windows, status menu and language picker in Proxy Settings. Reopen the app to check that
the choice persists independently of the current proxy profile.

## Sandbox and local build checks

```sh
python3 sandbox_probe.py
PB_SWIFT_SDK=macosx python3 test_local_build.py -v
```

The sandbox probe runs the resolver in a temporary App Sandbox application. The same Python
interpreter supplies its own audit token under four different launch paths. It checks both loopback
address families against the test profile, stale tokens, process exit and missing proxy configurations.
No sockets are opened. A passing probe still needs confirmation in the installed system extension.

The build checks operate on disposable copies of the Release project. Set `PB_SWIFT_SDK` to an
installed SDK (for example `macosx26.5`) to compile both targets for both architectures and check
the native CLI. Without the variable, the compile test is skipped. See the
[fork build notes](../INCLUDE_CHILDREN.md) for preparing a separate Xcode project. Choose
`--signing-mode development` for Apple Development on registered Macs. The default
`--signing-mode developer-id` retains the direct distribution settings.

## Signed loopback test without importing a profile

Install the signed app at `/Applications/ProxyBridge.app`, quit its GUI and set `APP_ID` to
the main bundle identifier. Run with Python 3.9 or newer.

```sh
PB_APP_ID="$APP_ID" python3 tree_cli.py
```

This starts the actual system extension and transparent proxy. Approve both when macOS asks.
The CLI uses a temporary profile from stdin containing just the two tree rules. The SOCKS5
listeners use ephemeral loopback ports. The CLI disables its own DNS proxy, so use a dedicated
test installation. The test checks TCP to 127.0.0.1 and ::1, including a stalled proxy. It does
not need the public internet. On exit it asks the CLI to clear its rules and stop the tunnel.
The system extension and approved network configuration remain installed. This does not import
anything into the GUI. Use the separate instructions below for the broader suites.

For the local fork, add `--resilience` to run 19 checks in total. If ProxyBridge DNS is
already enabled, add `--dns-enabled` to keep it enabled during the test. Use the same DNS
setting as the current profile. Do not run the CLI while the GUI is open.

```sh
PB_APP_ID="$APP_ID" python3 tree_cli.py --resilience --dns-enabled
```

The extended suite adds a temporary launcher matched by its full path, a loopback SOCKS5
listener with dummy authentication, a forced greeting reset, a stopped and restarted proxy
on the same port, a sibling control and 120 TCP requests. It also checks that a controlled
UDP relay receives IPv4 and IPv6 destination headers and returns the expected unique payload.
The relay answers locally for the two documentation addresses. This does not measure public
IPv6 reachability, external DNS, HTTP/3 or a real provider's egress IP. The final checks require
the running extension to log its startup rule preload and inherited TCP and UDP decisions.

## End-to-end tests

One-time setup:

1. Install and start ProxyBridge, approve the system extension and the network configuration when macOS asks.
2. In the app, create a profile and import `pbtest.pbprofile` (Profiles menu, Import). It adds five test proxies
   on `127.0.0.1` (SOCKS5 1080, SOCKS5 1081 with auth, SOCKS5 1082 black hole, HTTP 8080, HTTP 8081 with auth;
   the credentials `pbtest` / `pbpass` are dummies) and fifteen rules. Make it the active profile.
3. Python 3 and a C compiler must be available (`xcode-select --install`).
4. For a locally signed fork, set `PB_APP_ID` to the main app bundle identifier. The extension
   identifier is that value with `.extension` appended. The CLI suite checks the installed app ID.

Run:

```
python3 pbtest.py                  # functional replies hostnames stress dns leaks
python3 pbtest.py functional       # one suite
python3 pbtest.py tree             # optional, local TCP listeners and the test proxies only
python3 pbtest.py --slow           # also the idle UDP reaper test (2.5 minutes)
sudo -v && python3 pbtest.py       # `sudo -v` first so `leaks` and the DNS cache flush can run without a prompt
```

The runner starts the test proxies (`servers.py`) and builds `pbudp.c` itself. Rules match on process name, so
the tests run `curl`, `nc`, `openssl` and the small `pbudp` tool, which is why the profile has rules for those.
If the rules are not active it stops with a message instead of failing every test.

| suite | checks |
|---|---|
| `tree` | one Python executable, direct as a sibling and proxied under a Swift test parent at depths 1 and 2. For each of 127.0.0.1 and ::1 the port stays fixed. A stalled SOCKS5 handshake must never reach the listener. Requires the current test profile and Swift command line tools |
| `functional` | rules route correctly: SOCKS5, HTTP, HTTP with auth, DIRECT, BLOCK, no rule, UDP through SOCKS5 (with and without auth), a stuck proxy handshake is cut after about 20 s |
| `replies` | a SOCKS5 reply in the longer IPv6 form followed immediately by a banner, an HTTP `200` with a banner glued to the headers, a `407` whose headers contain "200" |
| `hostnames` | the proxy receives host names or IPs according to its own "Let proxy resolve DNS" box (flushes the DNS cache first when sudo is available, so the extension sees a fresh answer for each name) |
| `stress` | three bursts of 300 UDP flows (all closed, memory flat), 300 parallel TCP connections (all succeed, none left open) |
| `dns` | 200 uncached lookups through the DNS proxy all return the right answer |
| `idle` | 40 idle UDP flows are reaped after about 2 minutes while the app still holds the sockets |
| `leaks` | `leaks` on the extension reports 0 (the extension is a root process, so this needs sudo) |
| `cli` | the command line mode (`ProxyBridge --cli`): version and error handling, a profile piped in over standard input redirects traffic, a BLOCK rule works, a second CLI is refused, Ctrl+C clears everything. **Not in the default set:** quit the app first, and the build installed in `/Applications` must include the CLI |

### Hostname suite with a box unticked

`hostnames` expects every proxy to have "Let proxy resolve DNS (send hostname)" ticked (the default). To check that
the setting is per proxy, untick it on some proxies in the app and tell the runner which, by port:

```
python3 pbtest.py hostnames:off1080,8080
```

Those proxies must then receive IPs while the others still receive names.

## Not automated

- **BLOCK without any proxy configured.** Create an empty profile (new profiles start empty) with rules
  `openssl`, any host, any port, protocol BOTH, BLOCK and `nc`, any host, any port, UDP, BLOCK. With no proxies at all,
  `openssl s_client -connect example.net:443` must fail and `nc -u <ntp ip> 123` must get no reply.
- **Rule updates without a gap** (editing rules while traffic runs) and the **update download** need the GUI.
- **A client that half-closes** (`printf ... | nc`) cannot get a reply through a transparent proxy flow on macOS, the
  system closes the flow itself. That is a platform limit, so the tests keep stdin open.

## Notes

- `leaks` freezes the extension for several seconds while it scans, so it runs last. Names the system resolver
  answers from its cache (no DNS packet) are unknown to the extension and go to the proxy as IPs, that is the
  designed fallback. The `hostnames` suite flushes the cache first when sudo works.
- The tests need the internet (example.com, example.net, example.org, www.iana.org, www.apple.com, neverssl.com,
  `time.apple.com` for NTP and `sslip.io` for DNS). Set `PB_NTP_IP` to use a different NTP server.
- `192.0.2.0/24` is a documentation range. The tests use it for addresses nothing answers, the test proxies
  answer for a few of them by themselves.
- Everything the proxies see is logged to `work/events.log` (ignored by git).
- The test rules redirect `curl`, `nc`, `openssl` and `pbudp` traffic. Switch back to your normal profile afterwards.
