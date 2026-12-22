# CustomSettings Settings UI

## Terms

**设置项**: A row in a settings menu that presents a label, a current value, and a selection indication.

**自定义设置项**: A settings row supplied by a mod and displayed alongside the game's built-in rows.

**选中项**: The single row currently receiving menu focus and visual emphasis.

**视觉光标**: The left-side marker that identifies the selected row.

## 显示与本地化

**自定义项标签**: The display label supplied by a mod for a custom settings row.
_Avoid_: 自定义项名称, 标题

**原版本地化标签**: A built-in settings label whose displayed language is resolved by the game's localization system.
_Avoid_: 原版文本, 克隆文本

**本地化边界**: The ownership boundary between labels resolved by the game and labels supplied through mod localization support.
_Avoid_: 语言切换处理

<!-- extra-setup-matt-pocock-skills:glossary:start -->
## Operating contract terminology

**Authoritative checkout**:
The read-only repository root, branch or detached state, full object ID, and status snapshot taken at session start and rechecked before the first local mutation or branch creation. See [Session and checkout operations](AGENTS.md#session-and-checkout-operations).

**Authoritative issue read**:
A fresh direct read of tracker state used for requirements, writes, or closure decisions. See [Issue operations](docs/agents/issue-tracker.md#issue-operations).

**Handoff approval record**:
A record with `source`, `action`, `normalized_target`, `lifetime`, and `invalidators`, using `one-time` or `task` and matched exactly against the proposed action. See [Handoff approval records](AGENTS.md#handoff-approval-records).

**Tested tree state**:
The repository tree state covered by a verification result, recorded with the repository-native full object ID that produced it. See [Closure evidence](docs/agents/issue-tracker.md#closure-evidence).

**PARTIAL closure evidence**:
Closure evidence allowed only when all original ticket deliverables are complete but required verification evidence is missing, or when remaining scope has a clearly linked follow-up issue. It keeps the issue open unless separate approval records remaining scope and current or linked follow-up coverage. See [Closure evidence](docs/agents/issue-tracker.md#closure-evidence).
<!-- extra-setup-matt-pocock-skills:glossary:end -->
