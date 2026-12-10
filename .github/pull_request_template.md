## 改了什么

<!-- 一两句话说明变更与动机 -->

## 变更类型

- [ ] 修复 bug
- [ ] 新功能
- [ ] 文档
- [ ] 重构（不改变行为）

## 检查清单

- [ ] `bats tests/` 全部通过
- [ ] `shellcheck -x bin/nsw install.sh uninstall.sh lib/*.sh lib/adapters/*.sh platform/*.sh` 无告警
- [ ] 若修改了切换逻辑，对应的不变量用例已更新（见 README「核心不变量」）
- [ ] 若新增工具适配器，只实现了 `apply_proxy` / `apply_mirror` / `clean` / `detect`，未改动核心层
- [ ] 平台相关代码只出现在 `platform/` 下
