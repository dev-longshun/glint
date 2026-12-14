# 分支合并

1. 用户明确要求合并后，检查工作区和 `git log --oneline --left-right HEAD...<源分支>`，核实方向。存在可能混入合并的改动时先停。
2. `git merge --no-commit --no-ff <源分支>`。已是最新则结束。
3. 用 `git diff --name-only --diff-filter=U` 找冲突。双方独立新增等明确冲突自行合并；涉及逻辑取舍时说明双方意图和建议，等用户决定。不要整文件盲选一方或擅自 `git merge --abort`。
4. 锁文件优先用包管理器重建，工程清单检查引用完整性。暂存解决的文件，确认无未解决冲突或残留标记，核对 `git diff --cached`。
5. 按 `protocol-dev` 验证并交付合并结果。未能完成时说明当前合并状态。
