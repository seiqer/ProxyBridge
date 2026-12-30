# macOS 进程树规则

## 切换界面语言

在 **设置 → 语言**（**Settings → Language**）选择 **跟随系统**、**简体中文** 或 **English**。也可以按 **⌘,** 在“代理设置”窗口左下角切换。首次启动跟随系统的首选语言，中文使用简体中文，其他语言使用英文。选择后已打开的应用窗口会随之更新，重启后保留选择。

语言偏好仅保存在当前 Mac 上，切换、导入或导出代理配置不会改变它。配置名称、规则内容、CLI 输出和扩展的原始诊断日志保留原文。macOS 自带的菜单和系统对话框可能使用系统语言。

## 配置一条命令的规则

中文界面可按 **⌘R** 打开 **代理规则 → 添加规则**。在“进程 / 应用标识”中填写 `codex`，勾选“包含子进程”，将目标主机和端口都设为 `*`。需要 TCP 和 UDP 时选择“全部”，并选择支持 UDP 的 SOCKS5 代理。通常无需勾选“包含本机回环流量”。

在 **Proxy Rules → Add Rule** 中，把 **Process / Bundle Identifier** 设为 `codex`，勾选 **Include Children**。目标和端口设为 `*`，协议选择 **BOTH**，动作选择支持 UDP 的 SOCKS5 代理。一般保持 **Include localhost traffic** 关闭。只需要 TCP 时可选择 TCP。

- 规则覆盖 `codex` 自身和通过当前父子关系能追溯到它的进程。同一 shell 单独启动的 Python、curl 继续按其他规则处理。
- 若需区分不同安装位置，填写真实可执行文件的绝对路径。可执行文件名相同的多个实例都会匹配名称规则。脚本由解释器执行时，内核看到的可能是解释器，规则不会读取命令行参数。
- 把 `iTerm2`、`zsh` 或通用解释器作为根会扩大范围。启动工具的后台服务也可能是独立的根进程，须以实际祖先为准。
- 要给某个后代设例外，把该进程的具体规则放在进程树规则之前。纯通配规则沿用原有兜底优先级。

## 参考实现与取舍

| 参考 | 源码或手册中的做法 | 在这里的取舍 |
| --- | --- | --- |
| [ProxyBridge 基线](https://github.com/InterceptSuite/ProxyBridge/blob/27e192086903b92b625e23b82b52b3791b26968a/MacOS/ProxyBridge/extension/AppProxyProvider.swift) | 透明代理按新流匹配。已有审计令牌、进程路径缓存、预编译规则和 TCP、UDP 转发器 | 在原规则循环内增加祖先条件。两个入口共享归属和动作判断，保留现有握手、转发、超时及 DNS 映射 |
| [net-use 的进程树](https://github.com/jtianling/net-use/blob/f1aa1cc86fb0a4ad2b6cda943673672a9aa48a74/src/monitor/process_tree.rs#L58-L95) | 从根 PID 逐层枚举子进程，用集合去重。按程序名定位根时还要枚举 PID | 向下枚举适合从已知根盘点后代，快照会错过两次采集之间的短命进程。新流已有来源，按父 PID 向上查，工作量取决于深度。测试用反向枚举交叉核对 |
| [SplitPipe 的进程归属](https://github.com/gigimon/splitpipe/blob/de51669d4360a6d79a901cf9dba6f766e2f26469/SplitPipeProxy/OwnerResolver.swift#L19-L65) | 分开记录连接发起者与负责应用，用私有接口找负责者，按 PID 和版本缓存 | 同一终端下两条命令可能共用负责者。此功能只沿父子关系查询，不调用负责应用私有接口，也不将其作为失败回退。SplitPipe 为 GPL-3.0，本项目独立实现，未移植其代码 |
| [tunless 的 TCP 和 UDP 入口](https://github.com/bojieli/tunless/blob/9ef8dc80a1c2802ae4246c5a3af7b2573c006502/macos/Sources/TunlessExtension/TransparentProxyProvider.swift#L521-L630) | 两个入口按签名标识和审计令牌所指的路径选择流。TCP 超限仍接管并拒绝，UDP 在上游不可用时可丢包重试 | 采用统一入口判断和故障时保留拦截的原则。保留 ProxyBridge 每个 UDP 流一次决策的模型，不引入另一套逐包代理、DNS 仲裁或重试机制 |
| [Surge Mac 的进程规则](https://manual.nssurge.com/rules/process.html) | 支持文件名、完整路径、App 包前缀。Mac 6.13 起的 `include-children` 还匹配 macOS 负责进程，可覆盖部分代启动服务 | 借鉴每条规则单独开关及保留自身匹配的设计。沿用 ProxyBridge 不区分大小写的名称、路径及 `*` 模式。由 launchd 代启动且无真实父子链的服务不在此功能范围内 |

net-use 和 tunless 为 MIT 项目。未引入外部源码、依赖或新的权限。本仓库继续沿用 MIT 许可。

## 从设置到连接

定制版从主程序构建 2、扩展构建 14 起使用手动更新。帮助菜单和启动流程不检查上游版本。`--version` 显示本地构建号，`--update` 仅输出本地更新策略，不发起网络请求。替换版本前应保留经过验证的旧安装包。

1. `ProxyRule.swift` 在规则 JSON 和偏好字典中读写布尔值 `includeChildren`，缺失时取 `false`。完整配置的快照、导出、导入和 CLI 读取保留原字典。GUI 和 CLI 都通过 `RuleManager` 解析默认代理后发送规则。
2. 有启用的进程树规则时，GUI 和 CLI 发送 `setTreeRules`，普通列表继续用 `setRules`。这样旧扩展遇到未知动作会保留原规则，避免它忽略新字段后仅对主进程分流。新扩展先完整编译进程树列表，成功后一次替换，回复数量和能力确认。同步失败时，GUI 在规则页和日志中提示，CLI 报错停止。此时新规则尚未确认生效。完整配置里缺少开关的旧规则保持兼容，开关类型错误或开启后缺少动作会导致导入失败。
3. `AppProxyProvider.routeFlow` 排除应用自身流量，从签名标识和审计令牌解析真实发起者。扩展在锁内取得规则快照，释放锁后再查询进程。每条规则检查启用状态、回环、协议、目标和端口，进程部分优先匹配自身。只有需要继承时才查询祖先，整条流共用一次结果。多个祖先符合同一规则时记录最近的祖先。
4. `ProcessResolver` 用 `proc_pidpath_audittoken` 校验来源。祖先通过 `proc_pidinfo` 读取 PID、父 PID 和启动时刻，通过 `proc_pidpath` 取得路径。可读的 App 主程序还会尝试匹配其包标识。缓存最多 256 项，5 秒有效。来源键含 PID、版本和签名标识，祖先键含 PID、启动时刻和当前路径。不会跨流缓存父子关系或代理动作。
5. `ProcessTree` 在 PID 1 前停止，最多上溯 32 层。上级不存在、路径不可读、启动时间晚于下级或超过深度时，只保留已验证的近端祖先。采用结果前再次检查来源令牌，防止遍历期间来源进程执行 `exec` 后沿用旧身份。发现环路、来源令牌无效或复核时链路变化则放弃继承。不能还原已退出的父进程、脱离父进程的后台任务或共享服务的原始委托人。
6. 启用流量日志后，在 Activity 日志或 CLI 的 `--verbose 3` 中查看 `DEBUG`。例如 `source=curl[42] ancestor=codex[20] rule=#2 (codex) action=proxy-id`。序号对应当前规则列表。自身命中时不显示祖先。无法核验时记录 `ancestry stopped` 和原因。日志中的动作是匹配决定，握手是否成功要另查代理端。

## 策略边界

- 由本版 GUI 或 CLI 发起全新连接且有启用的进程树规则时，控制端用 `startTunnel(options:)` 预送完整的有序规则列表，不含代理服务器配置和密码。扩展在应用网络设置前编译规则。代理参数尚未下发时，已匹配的代理动作按不可用处理，显式直连和顺序靠前的例外照常生效。启动后仍检查规则同步结果。没有启用的树规则时沿用普通启动方式。
- 主窗口会提示隧道意外中断或规则同步失败。观察到隧道重连后，应用重新同步日志选项、代理配置及规则。没有独立的系统级断网保护。启动预加载只覆盖收到启动参数的扩展，无法控制隧道尚未启动或已退出期间的系统流量。
- 无法证明祖先关系时继续检查其他规则，无匹配时可能直连。进程树匹配无法覆盖扩展未运行、规则未加载或系统未交付的流。
- 已命中代理的流遇到代理配置缺失、无效或握手失败时不会改走直连。HTTP 代理和代理链无法传输 UDP，命中它们的 UDP 流会被阻断。这两处修复也影响旧规则。明确的 DIRECT 和 BLOCK 动作保持原意。
- 启用 Include Children 的 DEFAULT 规则在没有可用默认项时按 BLOCK 下发。若手动删除指定代理，对应进程树规则改为 BLOCK。普通旧规则在这两种配置操作中保留原有 DIRECT 行为。
- UDP 以首个目标决定整个套接字的策略。首个目标未知时，启用 Include Children 的规则只接受无限制目标和端口。旧规则保留原来的应用匹配行为。仅 TCP 明确捕获回环地址。
- SOCKS5 的 TCP CONNECT 成功不能证明 UDP 可用。UDP ASSOCIATE 需要返回可访问的中继地址和端口。返回全零 IPv4 或 IPv6 时，优先复用控制连接的对端地址。远端代理明确返回回环地址或 `localhost` 时，扩展关闭该流并在活动日志提示 `loopback UDP relay`。本机回环代理仍可使用回环中继。不会自动猜测公网中继或将 UDP 改成直连。普通中继域名仍交给系统解析。
- 只选择 TCP 会让 UDP 继续匹配后续规则。若要求未获代理的 UDP 也不能直连，应使用“全部”或另设对应的 UDP 阻断规则。节点无法转发 UDP 时，QUIC 等协议可能不可用。
- DNS 代理继续把系统 UDP 查询转发给原解析器，按 A 和 AAAA 响应建立域名映射。TCP 代理可以按已有设置发送近期域名。系统缓存、共享解析器、自行加密解析或同 IP 多域名都可能影响域名识别。此功能不保证系统 DNS 查询随子进程代理。若需覆盖该进程的全部目标，请使用 `*`。
- 使用“全部”协议时，应用自行发出的 UDP 53 请求也可能命中进程树规则。远端 SOCKS5 未必能访问本机所在网络的解析器。遇到域名超时时，应分别记录 TCP、UDP 和代理端收到的目标。不会自动插入直连 DNS 例外。
- 本机读取到的网卡地址不能证明请求出口。验证出口需要比对外部服务实际看到的来源地址。

## 无开发者证书时的验证

在仓库根目录运行以下命令。测试不会启动系统扩展、导入配置或发送网络请求。

```sh
bash MacOS/tests/logic/run.sh
python3 MacOS/tests/sandbox_probe.py
PB_SWIFT_SDK=macosx26.5 python3 MacOS/tests/test_local_build.py -v
```

- 第一条覆盖匹配、旧配置、规则消息、异常父链、DNS 映射、TCP 与 UDP 动作选择等。固定来源 PID、文件路径、目标、端口和协议，只变更 Python 与父进程之间的关系。
- 第二条给临时测试应用做 ad hoc 本地签名，仅启用 App Sandbox。独立 Python 进程提供自己的审计令牌。测试应用用真实的 `pbtest.pbprofile`、进程查询和规则代码，对 `127.0.0.1` 和 `::1` 分别核对同级、子进程、孙进程、故障代理规则。另测令牌版本改变、来源进程退出和代理配置缺失。这里验证的是路由决策，尚未经过 Network Extension 或 SOCKS5 握手。
- 第三条核对隔离工程并用 Swift 命令行工具编译两个目标的 arm64 和 x86_64 版本，检查架构并运行当前架构的 CLI 帮助。示例 SDK 适用于这次测试的机器，其他环境可选已安装的 `macosx` 或具体版本。省略 `PB_SWIFT_SDK` 只检查工程生成。编译测试需要支持 `-default-isolation` 的 Swift 编译器。

## 为 Fork 准备独立工程

本版本的 Release 配置实际从 `MacOS/ProxyBridge/` 读取两个 `Signing-Config-*.xcconfig`，与贡献指南的 `config/` 路径有差异。工程内还固定了上游描述文件名和嵌入的扩展文件名。可用下面的命令在仓库外生成全新的工程副本，原文件保持不变。

```sh
python3 MacOS/tests/prepare_local_build.py "$OUTPUT_DIR" --bundle-id "$APP_ID" \
  --signing-mode development \
  --team "$TEAM_ID" --app-profile "$APP_PROFILE" --extension-profile "$EXTENSION_PROFILE"
```

输出目录必须尚不存在。主应用使用自己的标识符，扩展用 `$APP_ID.extension`，应用组用 `group.$APP_ID`。指定团队及两个描述文件名称或 UUID。若只需要未签名的工程，省略 `--team` 和两个描述文件参数。每次更改源码后生成新的副本。脚本不读取钥匙串，也不安装或激活扩展。

两种模式都用 Release 构建。副本同步调整 GUI、CLI、扩展自身流量排除、日志子系统、应用组及嵌入文件名。主应用和扩展均只请求应用代理、DNS 代理两种 Network Extension 权限。按 [Apple 的开发与分发签名说明](https://developer.apple.com/forums/thread/737894) 选择模式。

| 参数 | 签名身份 | 两个目标请求的 Network Extension 权限 |
| --- | --- | --- |
| `--signing-mode development` | Apple Development | `app-proxy-provider`、`dns-proxy` |
| `--signing-mode developer-id`（默认） | Developer ID Application | `app-proxy-provider-systemextension`、`dns-proxy-systemextension` |

开发签名时，两个 macOS 开发描述文件均需授权目标 Mac、签名证书和共用的应用组。主应用另需 `com.apple.developer.system-extension.install`。准备好 Xcode 可见的描述文件和签名身份后构建。

```sh
cd "$OUTPUT_DIR"
env -u CPATH xcodebuild -project ProxyBridge.xcodeproj -scheme ProxyBridge \
  -configuration Release -destination 'generic/platform=macOS' -derivedDataPath DerivedData build
APP=DerivedData/Build/Products/Release/ProxyBridge.app
codesign --verify --all-architectures --deep --strict "$APP"
codesign -d --entitlements - "$APP"
codesign -d --entitlements - "$APP/Contents/Library/SystemExtensions/$APP_ID.extension.systemextension"
```

打包前和解压后都要核对文件权限。可将临时工作目录、签名材料和 ZIP 限制为仅当前用户可读。应用内部目录和可执行文件通常是 `755`，公开的 `Info.plist` 是 `644`。若构建过程使用 `umask 077`，系统安装的扩展可能无法向普通用户显示名称，即使签名验证通过。检查两端的 `Info.plist` 和目录访问权限，保留内嵌描述文件原有权限。只修正打包产物，保留系统管理的扩展目录原状。

按 [Apple 系统扩展安装说明](https://developer.apple.com/documentation/systemextensions/installing-system-extensions-and-drivers) 核对扩展路径、标识及版本。签名时出现 `unable to build chain to self-signed root` 需检查 [Apple WWDR 中间证书](https://developer.apple.com/help/account/certificates/wwdr-intermediate-certificates/)，Apple Development 证书通常由 G3 签发。保留系统默认信任设置。不要将证书、私钥、描述文件或签名参数提交到仓库。

## 分阶段验证

1. **离线逻辑**　在根目录运行 `bash MacOS/tests/logic/run.sh`。固定 Python 的 PID、路径、目标、端口和协议，只改变父进程。另用真实的 macOS 审计令牌和两个启动路径运行同一个测试程序。测试还覆盖缓存失效、优先级、异常链、配置传递、IPv6、域名、UDP 和代理选择失败。
2. **编译与签名**　两个 Swift target 使用 Xcode 文件系统同步组。完整验收须使用完整 Xcode 和两个目标各自有效的签名、标识符与描述文件。在上面准备的独立工程中构建 Release。确认本机实际运行的是含新功能的扩展。若日志出现 `proc_pidinfo denied` 或 `proc_pidpath denied`，记录被拒绝的接口和 PID，核实系统扩展的权限。
3. **受控回环**　安装到 `/Applications` 并退出 GUI 后，在仓库根目录运行 `PB_APP_ID="$APP_ID" python3 MacOS/tests/tree_cli.py`。脚本启动真实扩展，首次运行需在系统中批准。测试配置经标准输入传给 CLI，只使用两个测试父进程、回环目标和临时 SOCKS5 端口，关闭本应用 DNS 代理。测试结束后清空规则并停止隧道，系统中保留已批准的扩展和网络配置。若已通过 GUI 导入完整测试配置，可按 [测试说明](tests/README.md) 运行 `python3 MacOS/tests/pbtest.py tree`。对每个地址族，同一 Python 访问同一端口。要求同级进程只到监听器，子进程和孙进程经 SOCKS5 到达监听器，无响应代理有接入记录且监听器没有收到连接。
4. **真实出口**　使用独立测试配置，分别从目标命令的后代和普通 shell 运行同一客户端，固定目标与端口。记录日志中的发起者、命中祖先、规则、代理端请求、服务端出口和实际结果。覆盖 TCP、支持 UDP 的 SOCKS5、IPv4、IPv6 和域名。复测关闭选项、上游中断和恢复，确认中断期间代理流无直连，普通命令仍能按预期使用网络。

公网对照可用两个独立的 HTTPS 出口检测服务。每个服务在一轮中固定同一 IP、端口和 TLS 主机名。先用直连和显式 SOCKS5 各请求一次，只有两者都成功且出口可区分时才判定后续结果。再让同一 Python 解释器分别自行请求、启动系统 curl 请求，两种客户端都不指定代理。分别验证普通 shell、开启继承的 Codex 后代和关闭继承的 Codex 后代。匹配来源 PID、实际祖先 PID 和规则序号。只保留出口是否与各自基准一致的结论，避免将地址和凭据写入日志或仓库。
