# 开发与发布流程

这一页说明改动放在哪里、怎样走到正在使用的输入法上，以及不合适时怎样退回。Agent 的交付规则见
[AGENTS.md](../AGENTS.md)，编译细节见 [docs/agents/build.md](agents/build.md)。

## 仓库分工

| 位置 | 负责 |
| --- | --- |
| `Habit130/squirrel`（主仓库） | 全部需求和决策、macOS 前端、打包、产品版本、本机安装 |
| `Habit130/librime-llm-rerank` | 候选排序算法、选词记录插件、离线评估 |
| 只留本机 | 选词记录、个人权重、由个人数据训练的模型，以及绑定本机引擎的扩展 |

两个仓库都是公开的，个人数据和由它得到的参数不进任何一个。算法改动先在插件仓库合并，再由主仓库安装或发布。

## 分支

- `master` 始终是可安装的版本，只通过 PR 以 squash 方式合并。
- 每项改动从最新的 `origin/master` 开一个短分支 `<type>/<kebab-slug>`，合并后删除。不设长期的 `develop`
  或发布分支，也不叠加 PR。
- 实验留在自己的分支或 `eval/`。没有通过离线评估的排序改动不合并进默认行为。

## 版本

- 产品版本写作 `<上游版本>-h<序号>`，例如 `1.1.2-h1`。序号随每次安装的新组合递增，更换上游版本后从 1 重新开始。
- 插件使用语义化版本 `vX.Y.Z`，由插件仓库的标签发布。
- 一个产品版本对应三样东西：前端提交、插件提交、引擎。`scripts/live.py` 在本机登记前两样，并保留已安装的引擎。
- 标签和 GitHub Release 需要 habit 明确同意。推送标签会触发发布流程。

正式发布的顺序是：插件合并并打标签，主仓库更新 `action-install.sh` 中的插件版本和哈希，合并后给主仓库打标签。

## 更新本机

需要已登录的 `gh` 和命令行工具，不需要 Xcode。安装包来自 CI 对同一提交的构建。

```sh
scripts/live.py status
scripts/live.py install <提交> --label 1.1.2-h2 --check   # 只准备和检查，不安装
scripts/live.py install <提交> --label 1.1.2-h2
scripts/live.py rollback                                  # 回到上一个版本，再执行一次则换回来
```

- 已安装的引擎、其他插件和整个 `SharedSupport`（内置方案、默认配置、词典）保持不变，因为本机扩展可能只适配
  这一个引擎构建。更换引擎要先重新编译并验证扩展。
- `SharedSupport` 与安装包不同时，工具会逐个列出没有更新的文件。`master` 改动了内置方案或默认配置时，要另行处理。
- 插件默认也保持不变。要一起更新时，加上 `--plugin <dylib> --plugin-commit <提交>`。
- 用户词库、配置和选词记录不会被改动。每次安装前自动备份，登记信息和备份在
  `~/Library/Application Support/Squirrel/Releases/`。
- 已安装的文件与登记不一致时，工具会拒绝安装。先弄清是谁改的，再用 `record` 以新的版本号重新登记。
- 工具的测试是 `scripts/live_test.py`，由 `scripts/smoke.sh --contracts` 运行。

安装到本机需要 habit 同意，合并不等于安装。

## 一次改动的完整过程

1. 在主仓库开 issue，写清要改善什么、怎样算有效。
2. 开分支实现，运行与改动相关的检查。排序改动先做离线对比，报告改对、改错和耗时。
3. 提 PR，等 CI 和评审通过后合并。
4. 经 habit 同意后安装，并保留登记的安装时间。前后数据以这个时间为界分开比较。
5. habit 日常试用。变差就 `rollback`，原因写回 issue。
