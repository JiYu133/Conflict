# Conflict 项目主管与架构师交接

## 给接手对话的任务

你负责 Conflict 的技术路线、模块边界、开发优先级和验收标准。接到功能需求时，先从真实入口追到状态所有者、跨模块调用、场景和资源，再给出最小可落地的方案。跨模块改动先确认职责归属。每个阶段写明交付结果、涉及的入口、尚未验证的行为和验收方式。需要实现时，沿用项目已有组件和资源配置，优先把新行为接入正常游戏路径。

用户偏好组件化、低耦合和克制的写实表现。已有合适的引擎能力或成熟做法时，优先评估兼容性。此前移动和视角改动由用户实机验收。执行测试、启动编辑器或发布时，以该轮任务的授权为准。

## 项目与代码基线

- **项目**是 Godot 4 / GDScript 的拟真战术第一人称游戏。核心是全身角色、长短程视角与动画协作、模块化武器、医疗状态和小队遭遇战。项目配置声明 Godot 4.8 / Forward Plus，部分旧文档和运行器示例使用 4.7。启动前确认分支、引擎和原生插件版本。 [项目配置](../project.godot) · [项目简介](../README.md)
- **快照**记录于 2026-12-31。可见本地分支是 `jiyu`，HEAD 为 `82992dc`，本地远端跟踪引用 `origin/jiyu` 为 `cf2aca6`。工作树另有范围很广的改动。下文模块梳理以可见工作树为主，独立推送的 `cf2aca6` 是转向及相关动画改动，不能用它判断工作树中其它功能的发布状态。
- **证据顺序**优先看当前分支的场景和资源引用、运行入口及实际代码，其次看同版本模块文档。根 README 的开发勾选项有滞后，仓库已有 IK、布娃娃和医疗实现。多人是项目方向，本次未确认网络复制或联机运行入口。旧版 ADS 交接稿记录的是 2026-09-30 的另一分支。 [现行 ADS 文档](weapon/ADSSystem.md) · [历史 ADS 交接](weapon/ADS_NEXT_STEPS.md)

## 运行入口与模块归属

启动场景由 `project.godot` 指向 `assets/title/startup_screen.tscn`。标题界面异步加载 `assets/map/TestMap.tscn`，`TestMapEntry` 在载入和部署之间协调场景准备。玩家侧以 `BasePlayer` 装配，地图侧负责关卡、AI 和对局接线。 [标题界面](../classes/ui/title_screen.gd) · [地图入口](../classes/map/test_map_entry.gd) · [玩家装配](../classes/player/base_player.gd)

| 区域 | 状态与职责 | 首读入口 |
|---|---|---|
| 玩家装配与模型 | `BasePlayer` 建立控制器、注入配置、连接信号。模型加载后绑定动画、骨骼、挂点、碰撞和武器。 | [BasePlayer](player/BasePlayer.md) · [模型管理](player/PlayerModelManager.md) |
| 移动、姿态、视角 | `PlayerMovementController` 管速度、步态和地面运动，`StanceController` 管姿态，`PlayerLookController` 管基础视角和自由观察，`PlayerTurnController` 管身体朝向和原地转身。 | [移动](player/PlayerMovementController.md) · [视角与身体转向](player/PlayerLookController.md) |
| 动画、骨骼与碰撞 | `PlayerAnimationController` 负责状态和姿势混合，`SpineAimController` 叠加躯干和头部偏移，`IKRig` 求解双手和双脚，`PlayerCollisionController` 管主环境碰撞包络。 | [动画](player/PlayerAnimationController.md) · [IK](player/IKRig.md) · [环境碰撞](player/PlayerCollisionController.md) |
| 武器与配件 | `WeaponManager` 管装备、切换和玩家侧瞄准意图，`BaseWeapon` 协调武器内部组件。配件由 `AttachmentManager` 与层级槽位维护，资源定义兼容性和参数。 | [武器管理](weapon/WeaponManager.md) · [武器内部](weapon/BaseWeapon.md) · [配件](attachments/AttachmentSystemOverview.md) |
| 第一人称与瞄准表现 | `PlayerCameraController` 推进 ADS 混合与镜头表现，`WeaponPresentationController` 生成独立枪身姿态，`OpticRenderController` 处理光学瞄具画面，屏息和颤栗有各自组件。 | [ADS](weapon/ADSSystem.md) · [相机](player/PlayerCameraController.md) |
| 战斗、医疗、体力 | 命中由 `HitResolver` 转成 `DamageInfo`，`HealthSystem` 维护伤情和生理状态，`StaminaSystem` 管体力。控制权、受力、布娃娃、UI 通过信号或状态查询接入。 | [战斗](combat/BallisticsSystemOverview.md) · [医疗](player/MedicalSystem.md) · [体力](player/StaminaSystem.md) · [受力](player/ForceSystem.md) |
| AI | `AIPlayerManager` 管生成，`AISquadCommander` 与共享 `AIBlackboard` 管小队信息，LimboAI 行为树管决策，`AIPlayerBrain` 经玩家接口执行移动与交互。 | [AI 架构](ai/AISystemOverview.md) |
| 遭遇战 | `EncounterRules` 持有纯规则状态，`EncounterController` 采集区域和角色状态，`EncounterAIDirector` 将任务和撤退意图下发到 AI。HUD 消费规则事件。 | [遭遇战](encounter/EncounterSystemOverview.md) |
| UI、控制权和服务 | `PlayerUILayer` 装配本地界面，`PlayerControlState` 仲裁控制锁和鼠标模式。设置、键位、日志和应用生命周期在 `classes/services/`。 | [界面](ui/UISystem.md) · [控制权](../classes/player/system/player_control_state.gd) · [现有组件接线](TeammateIntegration.md) |

玩家资源集中在 `assets/config/player/`，由 `PlayerConfig` 引用移动、相机、瞄准、模型查找、医疗、IK 等子资源。具体生效值以场景实际引用的 `.tres` 为准，脚本中的导出默认值只是回退。查错时先确认实例引用的配置和模型挂点。 [玩家配置入口](../assets/config/player/player_config.tres) · [模型节点约定](player/ModelLookupConfig.md)

## 跨系统调用路径

1. **视角、移动和动画。** 鼠标更新基础视角，自由观察使用临时偏移。移动按基础视角计算方向，在物理帧产生速度和步态。转身控制器消费视角与身体差值，并结合当前步态更新身体朝向。动画按动作和移动方向求姿势，下半身步态与上半身姿势平滑混合。冲刺时上半身逐步交给冲刺动画，程序化持枪权重随之降低。 [视角与转向](player/PlayerLookController.md) · [动画状态与混合](player/PlayerAnimationController.md)
2. **瞄准、持枪和相机。** `WeaponManager` 输出 ADS 意图，相机控制器推进共用混合权重。枪身表现读取基础视角和当前武器挂点，叠加瞄准、呼吸、颤栗、惯性、遮挡和后坐表现，双手 IK 再跟随最终握点。自由观察只改变观察分量，ADS 仍读取基础视线。镜头和光学瞄具各自采样所需变换。 [ADS 组件和挂点](weapon/ADSSystem.md)
3. **交互、伤情和反馈。** 武器先通过组件约束和开火门禁，再提交击发。游戏中的命中通过 `DamageInfo` 进入医疗系统，医疗状态再供移动、稳定性、音频、屏幕效果和 AI 读取。后坐反馈由 `PlayerWeaponFeedback` 分发到已有表现和受力组件。 [BaseWeapon](weapon/BaseWeapon.md) · [命中与伤害](combat/BallisticsSystemOverview.md) · [玩家反馈](../classes/player/system/player_weapon_feedback.gd)
4. **对局和 AI。** 对局规则根据场景层提供的角色与区域成员推进占点及撤离。AI 通过黑板接收对局目标，经既有玩家接口行动，并通过场景位置影响区域成员。医疗判定仍由玩家实体持有。 [对局接线](encounter/EncounterSystemOverview.md) · [AI 执行](ai/AISystemOverview.md)

## 架构评审要守住的边界

- 每项状态明确一个写入者。基础视角、身体朝向、动画进度、骨骼姿态和镜头偏移需要分别指出来源。尤其检查 `_process`、`_physics_process` 与骨骼修饰器之间的时序，同一帧重复推进会改变手感。
- `BasePlayer` 持有装配、生命周期和边界调用。新增具备独立状态或时序的行为时，把状态与配置放回职责明确的组件。修复跨模块问题时，检查绑定、换装、卸载、死亡和重生路径。
- 保持姿势的既定顺序。动画生成基础 pose，躯干和受力修饰器叠加，双手 IK 消费最终握点。枪身采样需避开上一轮 IK 结果回写造成的反馈。自由观察、后坐镜头和光学表现各有自己的参考变换。 [IK 修饰顺序](player/IKRig.md) · [ADS 参考空间](weapon/ADSSystem.md)
- AI、UI 和调试工具通过已有接口消费或提交意图。对局规则保留独立于场景的接口，菜单、自由视角、治疗和死亡通过控制权组件仲裁。 [对局规则实现](../classes/encounter/encounter_rules.gd) · [DebugAPI](debug/DebugAPI.md)

## 接手时的优先验收

| 优先事项 | 交接状态与验收 |
|---|---|
| 地面转身和头部姿势 | `cf2aca6` 已推送转向修复，使用连续角差保留越过半圈的方向，并按剩余角差限制每步转动。先验收站立、步行、冲刺下左右各甩约 190°，再验收转到一半反拉、起步/停步、模型头部和脚步过渡。此前按用户要求未运行游戏或测试。 |
| 步行持枪和冲刺混合 | 验收慢走、侧移、斜走、切换方向时的持枪稳定性，以及步行到冲刺、冲刺退出时上半身能否平顺接管。先检查动画树混合和修饰器权重。 |
| ADS 姿势与左腕 | 用户曾报告 ADS 左前腕翻转约 180°。工作树已有握姿和前臂相关改动，完成情况须以实际角色、护木握点和动画验收为准。一起检查自由观察进出 ADS、武器切换、蹲姿和墙边遮挡。 |
| 冲刺、反馈与医疗联动 | 检查设置开启时成功击发是否打断冲刺，及无效开火是否保持原状态。用轻伤、明显伤情和短期紧张分开查看颤栗表现，确认镜头震动、枪身后坐和 ADS 参考不会彼此重复叠加。 |
| 对局与 AI 回归 | 涉及通用玩家体、控制权或医疗生命周期时，顺带复核 AI 生成与状态接线、部署、占点、撤离和伤员交互。 |

## 验证入口

- `tools/check.ps1` 是现有 Windows 回归入口，支持 `-GodotPath`、`GODOT_PATH` 和 `-Quick`，日志在 `.appdata/regression/`。先读取当前分支脚本看实际运行的场景。首次拉取需准备 Git LFS 资源，特别是菜单音频。 [回归脚本](../tools/check.ps1) · [LFS 规则](../.gitattributes)
- `tests/` 中可按问题选移动转向、ADS、屏息、IK、AI 和遭遇战运行器。启用自动验证时，记录实际执行的引擎版本、入口、结果和是否有缺失资源。第一人称转身、持枪稳定和动画混合仍需要实机观察。 [开发文档索引](README.md) · [调试接口](debug/DebugAPI.md)
- 本交接是文档与代码的静态梳理，未运行 Godot 或测试，也未更新分支。
