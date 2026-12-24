# GazeLab 版本演进与恢复索引
main 保留原有 Git 历史及现在的源代码。历史快照分支只做保存，不合并或覆盖 main。
| 版本 | 证据及状态 | Git 入口 |
|---|---|---|
| 1.1（2026-12-18） | 1.1 ZIP 与标签 v1.1 的 8 个源文件逐字节一致 | v1.1 |
| Codex 初始交接 | GazeLab-Codex.zip 的 8 个源文件与原提交 eee8f7f 逐字节一致 | eee8f7f |
| 2.0.1、2.1、2.2、2.3、2.4 | 在原工程找到 ZIP 安装包，内无 Swift 源文件；只作为安装包留档，不伪造 Git 源码 | 原 ZIP 尚在 |
| 2.11、2.12、2.13、2.14、2.14.1 | 找到对应 .app，未找到这些版本独立源码；App 原样保留 | 原工程内 .app |
| 2.15 原始快照（2026-12-21） | GazeLab-2.15.zip 中 50 个 Source 文件与原工程当前源码一致；完整保留包内源码、测试和所需模型资源 | archive-2.15-original (b7f8d99) |
| 2.15 独立再迭代 | 与原 ZIP 有 8 个 Source 文件差异，包括校准、窗口测试及 CameraStartup；独立仓库历史也归档到此 | archive-2.15-independent (0cf9179) |
| 当前原工程 | 继续在 main 开发，保留此前提交与本地管理规范 | baseline-2026-12-22、main |
2.15 原 ZIP 的源码快照是恢复提交，日期为恢复时，不是假造旧提交。独立版继续在其独立目录维护，需合并时先比较两个分支，不能直接覆盖。旧安装包没有被移动或删除，不纳入 Git。模型资源仅本地归档，公开前审查许可。查看：git log --all --oneline --decorate；对比：git diff archive-2.15-original archive-2.15-independent -- Source。
