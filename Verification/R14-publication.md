# R14 B77 · main 发布预检 / Publication preflight

Baseline: the supplied R14 v0.9.49 / Build 77 ZIP. Its 429 outer SHA-256 entries and 224 original source SHA-256 entries matched. This publication retains the build/version and adds four narrowly scoped source interlocks: recheck radio ownership at GATT connect, at both legacy live entry points, in the unified wizard's busy predicate, and at the ZIP action boundary. No new active vehicle operations, permissions or license.

本轮不编译、不生成 IPA、不运行 Apple SDK 或签名安装，不触发 GitHub 构建。Swift 前端仅解析语法；Xcode 工程成员及资源、NoRoot 权限范围和来源元数据检查已通过。

The source contract guards do not establish race-free physical behavior. CoreBluetooth disconnection is asynchronous; vehicle compatibility, background restoration, genuine haptics, full Apple type checking, signing and native UI remain unverified.

Documentation: refreshed Chinese and English README/features/user guide, current-version operation card, source attribution and 16 prototype states across three contact sheets. The screenshots are browser renders using demo data; test controls omitted for presentation. Native UI is not depicted as tested.

Prior R14 test evidence is in [R14-prior-audit.md](R14-prior-audit.md); its 609 reported passes and 26 skips are historical relative to these publication changes, not rerun counts. Source checks and prior audit do not certify the app as compiled or conflict-free.

Executed on the publication snapshot: 338/338 pure Python and source checks (including 3 new interlock contracts); 97/97 MultiEndpoint offline tests; 9/9 synthetic-DOM JavaScript tests. Six C-compiling tests were excluded at the user's request. Swift syntax-only parse of app/core, extension/core and test sources passed; 71 Python files, 4 plist/entitlement/privacy files, 1 JS file and 4 shell scripts passed the preflight at that stage. No native compilation or native/hardware test was run.
