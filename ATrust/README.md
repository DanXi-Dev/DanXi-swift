# ATrust

独立的网关控制与 TCP 隧道库，只使用 Foundation、Network、Security 和 CryptoKit，没有其他 Swift Package 依赖。

- `ATrustConfiguration`：调用方注入网关、身份域、OAuth client ID、Keychain 命名空间、目标范围和附加证书 pin。库内不包含复旦／树洞域名。
- `ATrustProvider`：持有账户对应的会话与连接；只通过 `(URL) async throws -> URL` 回调取得授权结果，不读取密码或呈现 UI。
- `ATrustControl`：处理网关的授权、会话恢复和资源列表。
- `ATrustTransport`：URLSession 与仅绑定 `127.0.0.1` 的认证 SOCKS5 桥。目标必须同时满足调用方范围和网关资源授权；内层 HTTPS 仍由 URLSession 校验。

请求发送后不会自动重放。取消或关闭会释放连接。存储使用仅本机、解锁后可访问的 Keychain 项，业务账户 token 不进入库。

应用装配在 `CampusIntegration`。手动登录和测速工具在 `Research`，不属于此包，不随 App 链接。

验证：`swift test --package-path ATrust`。测试使用虚构地址与本地协议数据，不需要登录或访问学校服务。
