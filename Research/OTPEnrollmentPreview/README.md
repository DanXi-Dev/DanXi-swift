# 校园动态口令模拟器检查

该工程使用 App 的 UISAuthenticationUI。测试账号和密钥为 RFC 测试数据，不访问真实账号。测试覆盖手动输入设置密钥、关闭时放弃、确认后保存到钥匙串，以及移除本机口令。二维码相机扫描需要真机。

在本目录运行 xcodegen generate，然后在 Xcode 中对 OTPEnrollmentPreview scheme 执行 Test。
