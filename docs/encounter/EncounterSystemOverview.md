# 遭遇战系统概览

## 核心理念

**规则是纯数据对象，场景负责采集和接线。** `EncounterRules` 接收角色 ID、阵营、存活和失能状态、区域成员、长按输入与时间增量。`EncounterController` 在物理帧采集碰撞体重叠和布娃娃位置，并转发规则事件。原型单独登记本地玩家的 ID。

这样拆的直接收益：对局规则可以在无场景的测试里逐帧推进（见 `tests/encounter_rules_check.gd`），不需要实例化地图、玩家或 AI。

目标点控制达标或战斗计时耗尽时开启撤离。队友可以先行撤离，本地玩家仍可继续作战、等待救援或撤离。

## 文件结构

```
classes/encounter/
├── encounter_rules.gd         ← 纯规则状态机（RefCounted，无场景依赖）
├── encounter_controller.gd    ← 场景层：接线 Zone / HUD / AI
├── encounter_config.gd        ← 对局参数资源
├── encounter_zone.gd          ← 目标点/撤离点区域（Area3D）
├── encounter_ai_director.gd   ← 把对局状态写进 AI 黑板
├── encounter_hud.gd           ← 对局状态显示
├── encounter_prototype.gd     ← 原型场景装配
└── medical_treatment_component.gd  ← 队友互救（拖曳/止血/唤醒）
```

## 对局状态机

`EncounterRules.MatchState`：

```text
DEPLOYMENT → ACTIVE ── 目标点控制达标 → OBJECTIVE_SECURED → EXTRACTION_OPEN
                └──── 战斗计时耗尽 ───────────────────────→ EXTRACTION_OPEN
```

| 状态 | 含义 |
|---|---|
| `DEPLOYMENT` | 部署准备阶段，`deployment_duration` 为 0 时直接跳过 |
| `ACTIVE` | 对局进行中，计时开始 |
| `OBJECTIVE_SECURED` | 目标点控制满 `objective_control_duration` |
| `EXTRACTION_OPEN` | 可进入撤离区并累计撤离时间 |
| `MATCH_SUCCESS` | 本地玩家撤离，且友方占领目标 |
| `MATCH_PARTIAL_SUCCESS` | 本地玩家撤离，友方任务未完成 |
| `MATCH_FAILED` | 本地玩家死亡，或倒地时长按 **G** 满 5 秒主动结束 |

结算分别记录友方任务是否完成、本地玩家是否生还、是否撤离及是否以伤员身份撤离。已撤离的队友计入团队撤离人数，由原型通过 AI 管理器移出场景。

## 目标点控制

`ObjectiveState` 独立于对局状态：`UNCONTROLLED` / `CONTESTED` / `RU_CONTROLLED` / `UA_CONTROLLED` / `SECURED`。

占点只计入存活且能行动的角色。双方同时在区内时，状态转为 `CONTESTED`，控制进度暂停。单方独占时继续累计，达到 `objective_control_duration`（默认 90 秒）后转为 `SECURED`。

## 撤离与长按结束

能行动的角色通过主碰撞体与撤离区重叠来进入撤离判定。存活的倒地伤员以模拟中的布娃娃骨盆位置为准。伤员和队友都在撤离区内时，队友正在拖行伤员或完成一次治疗即可取得资格。松手后，仍存活且倒地的伤员只要留在区内，就继续累计撤离时间。离区会重置进度，倒地伤员再次入区时需要重新取得资格。

本地玩家倒地时可随时长按 **G** 5 秒结束对局，施救和拖行期间也可使用。松键、恢复行动能力、打开占用输入的界面或窗口失焦都会重置长按。同一物理帧内若本地玩家完成撤离，优先按撤离结算。完全昏迷时隐藏普通目标 HUD，保留医疗与救援提示、长按提示，以及结算结果。

## EncounterConfig

| 分组 | 字段 | 默认 | 说明 |
|---|---|---|---|
| Match | `match_duration` | 600.0 | 战斗计时（秒），耗尽时开启撤离 |
| Match | `deployment_duration` | 0.0 | 部署阶段时长；0 = 跳过 |
| Match | `objective_control_duration` | 90.0 | 目标点控制满多久算 `SECURED` |
| Match | `extraction_duration` | 20.0 | 在撤离区停留多久算撤离成功 |
| Match | `player_faction` | 0 | 玩家所属阵营 |
| Zones | `objective_radius` | 8.0 | 目标区半径 |
| Zones | `extraction_radius` | 5.0 | 撤离区半径 |
| Zones | `max_medical_distance` | 2.5 | 队友互救的最大距离 |
| Zones | `player_spawn_position` / `player_spawn_yaw_degrees` | — | 玩家出生点与朝向 |

区域半径通过 `EncounterZone.set_radius()` 配置 `Area3D`。占点使用主碰撞体重叠，伤员撤离使用同一套区域形状判断骨盆位置。

## 与 AI 系统的接线

`EncounterAIDirector` 将目标与撤离信息传给 AI 黑板。见 [AI 系统概览](../ai/AISystemOverview.md)。

```text
EncounterRules（对局状态）
        ↓ 信号
EncounterAIDirector
        ↓ 写入
AIBlackboard.objective_position / extraction_position / retreat_order
        ↑ 读取
AIPlayerBrain
```

AI 救援任务通过 `AIPlayerBrain` 查询已登记的角色和当前开放的撤离区，并调用共享的 `MedicalTreatmentComponent` 实施拖行和急救。`EncounterController` 根据实际区域重叠、伤员位置与救援动作上报，`EncounterRules` 推进占点、撤离和结算。

## 队友互救

`MedicalTreatmentComponent` 为玩家和 AI 提供同一套队友拖行与急救接口。拖行驱动布娃娃骨盆，治疗受 `max_medical_distance`（2.5 米）限制，并通过 `BasePlayer.CONTROL_LOCK_MEDICAL` 暂停施救者的移动输入。

## GUI 入口

在 Godot 打开 `assets/map/encounter_prototype.tscn`，按 **F6** 运行当前场景。也可在 `TestMap` 的控制台输入 `encounter_start`。结算后按 **Esc** 打开暂停菜单并返回标题画面。

## 测试

`tests/encounter_rules_check.tscn` 同时覆盖规则的纯数据输入，以及场景中的目标区和撤离区重叠判定。测试使用自己创建的角色碰撞体。
