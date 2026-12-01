# MultiEndpoint — offline diagnostics

Current integrated NineBotTrace B97-R2 slim provides the authoritative iOS source at the repository root. This directory retains the actively used offline ATT/HID/PKLG, bundle and cross-source timeline utilities, tests, and sample inputs. The superseded R9 patch application/reconstruction helper and its five patch-only tests have been retired from the current tree. Do not reapply historical patches to this project. `legacy/` contains parsers still imported by current offline tools; they are retained deliberately.

本目录保留当前仍在使用的离线解析、数据融合、证据检查和示例。旧 R9 补丁工具已移出主工程；`legacy/` 中被现行工具引用的解析器继续保留。

```sh
python3 -m unittest discover -s MultiEndpoint/tests -p 'test_*.py'
```

[返回项目首页](../README.md)
