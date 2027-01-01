# Conflict 项目主管与架构师交接

## 给接手对话的任务

你负责 Conflict 的技术路线、模块边界、开发优先级和验收标准。接到功能需求时，先从真实入口追到状态所有者、跨模块调用、场景和资源，再给出最小可落地的方案。跨模块改动先确认职责归属。每个阶段写明交付结果、涉及的入口、尚未验证的行为和验收方式。需要实现时，沿用项目已有组件和资源配置，优先把新行为接入正常游戏路径。

架构与功能说明以当前场景、资源引用和代码为准；行为状态、模块职责或验证入口变化时，应同步更新相关文档。

## 项目与代码基线

- **项目**是 Godot 4 / GDScript 的拟真战术第一人称游戏。核心是全身角色、长短程视角与动画协作、模块化武器、医疗状态和小队遭遇战。项目配置声明 Godot 4.8 / Forward Plus。启动和运行测试前确认引擎及原生插件版本。 [项目配置](../project.godot) · [项目简介](../README.md)
- **证据顺序**优先看当前分支的场景和资源引用、运行入口及实际代码，其次看同版本模块文档。根 README 的开发勾选项有滞后，仓库已有 IK、布娃娃和医疗实现。多人是项目方向，网络复制或联机运行入口仍需以实际代码确认。 [ADS 文档](weapon/ADSSystem.md)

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
| UI、控制权和服务 | `PlayerUILayer` 装配本地界面，`PlayerControlState` 仲裁控制锁和鼠标模式。设置、键位、日志和应用生命周期在 `classes/services/`。 | [界面](ui/UISystem.md) · [控制权](../classes/player/system/player_control_state.gd) |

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

## 运行与验证

- 启动游戏：在 Godot 4.8 项目管理器中打开仓库的 `project.godot` 并运行项目。标题界面异步载入 `assets/map/TestMap.tscn`，等待地形草地准备完成后显示部署简报；部署后进入测试地图。
- 启动遭遇战原型：进入地图后在开发控制台运行 `encounter_start`。原型按默认配置生成一名玩家、三名友方 AI 和四名敌方 AI；可从控制台文档查看其他调试操作。 [DebugAPI](debug/DebugAPI.md) · [遭遇战系统](encounter/EncounterSystemOverview.md)
- 自动回归：Windows 环境可运行 `tools/check.ps1`。`-Quick` 执行导入、项目加载和指定场景加载；完整模式还执行脚本中列出的场景运行器。支持显式 `-GodotPath` 或 `GODOT_PATH`，日志写入 `.appdata/regression/`。该脚本不等同于对所有项目功能的覆盖。 [回归脚本](../tools/check.ps1)
- `tests/` 同时包含可独立运行的场景检查和脚本检查。按改动选择相关入口；角色手感、动画、视觉效果及地图部署仍需在图形环境中验证。测试结果应记录实际引擎版本、运行入口及缺失资源，不从测试文件存在推断测试已通过。
- 项目使用 Git LFS 保存部分美术和音频资源；克隆后若资源未取回，按仓库 `.gitattributes` 配置安装并拉取 LFS 对象。 [.gitattributes](../.gitattributes)
