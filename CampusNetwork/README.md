# CampusNetwork

独立、无第三方依赖的 Swift 请求边界。业务代码提交原始 `URLRequest`，不参与 VPN 登录、URL 改写或通道续期。

## 装配边界

默认装配真正的 `ATrustProvider`，通过校方授权网关和 TCP 隧道传输社区、图片、空教室请求。没有 WebVPN，不使用 HardConnect。`SystemHTTPTransport` 保留为手动应急通道：「高级设置 → 网络诊断 → 仅使用校园网或系统 VPN」。

```text
社区 / 图片 / 空教室 → Utils.CampusAccess → CampusNetwork.CampusHTTPClient
                                                    ↓
                                         CampusHTTPTransport
                                                    ↓
                                     CampusIntegration.CampusRouter
                                      ↙                     ↘
                           ATrust.ATrustProvider     SystemHTTPTransport
                                    ↓
                          独立 UIS 授权回调
                                    ↓
                    UISAuthentication + UISAuthenticationUI
```

- `CampusNetwork` 只依赖 Foundation，不依赖厂商、身份、Keychain、SwiftUI 或业务模块。
- `CampusIntegration` 是唯一组合入口，连接已有 UIS 凭据、独立身份包、aTrust 包和验证界面。App 调用 `CampusConnection.prepare()`，根视图安装 `CampusConnectionUI`。
- `ATrust` 是零外部包依赖的协议库，通过回调获得授权结果，不读取 UIS 密码。网关、范围和 pin 在 `CampusIntegration` 注入，Mac 研究可执行程序已移至 `Research/ATrustNativeCheck`。
- `UISAuthentication` 负责大学身份，和 VPN 厂商无关；原生验证 UI 按服务器提供的方法显示。不绕过学校要求的 MFA。
- `CampusHTTPClient.handles` 明确限制服务范围；普通公网图片和自定义地址继续用普通网络。
- 学校更换 VPN 时替换适配器及装配层。系统通道不依赖校方私有协议，作为后备方式。

## 请求和诊断

连接层每个请求只发送一次，不自动重试、探测写操作、改写方法或切换通道重发。业务明确 401 后的 token 刷新仍归业务认证层。写入超时、断线或异常 HTML 提示结果不明，先确认是否成功；客户端不能代替服务端幂等去重。

系统传输复用读写 URLSession；aTrust 复用临时 URLSession 和仅绑定 `127.0.0.1` 的随机认证 SOCKS5 桥，系统代理配置禁止失败后直连。桥承载真实学校流量，不是模拟业务服务器。最多 16 个连接、每次读取 64 KiB，无系统 VPN 扩展或特权守护进程。

轻量诊断保留 200 条内存事件、最多 128 KiB 失败上下文。只记录类别与数值，不收集 URL、账户、密码、Cookie、请求头或正文，不自动上传。通道名区分内置连接和系统路径，无法识别系统 VPN 厂商。

`LegacyStateMigration` 一次性移除旧开关和旧 WebVPN Cookie，是生产代码中唯一保留旧厂商字符串的地方，不执行旧认证或联网。

## 验证

`swift test --package-path CampusNetwork` 检查请求保真、失败后单次发送、取消、账号错误和服务范围。另运行 `swift test --package-path ATrust` 和 `swift test --package-path UISAuthentication`。研究记录属于各次测试快照，不代表当前改动已经完成真机或学校认证回归。
