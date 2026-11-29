# NineBotTrace 0.9.38 / Build 66 Mac 本地验证步骤

在 MacBook Air 解压 `NineBotTrace-NoRoot-B66.zip` 后，可在终端执行：

```bash
bash Tools/build_iphoneos.sh
bash Tools/verify_macos_release.sh
```

预期产物：`NineBotTrace-0.9.38-B66-unsigned.ipa`（或直接用 Xcode 打开 `NineBotTrace.xcodeproj` 使用个人 Apple ID 签名装入 iPhone，首页确认显示 `0.9.38 / B66`）。

多通道离线融合命令示例：
```bash
python3 Tools/desktop_diagnostics_companion.py --merge-wizard wizard.json --merge-gatt ninebot-gatt-xxx.jsonl --report-out merged-b61.json
```
