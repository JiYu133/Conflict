# StaminaSystem

本地角色默认步行，按住 Shift 并向前移动时可冲刺。体力系统每个物理帧读取[移动控制器](PlayerMovementController.md)的冲刺状态和角色在地面的实际水平位移。

| 条件 | 体力变化 |
|---|---|
| 冲刺 | 按 `sprint_cost_per_sec` 持续消耗，负重可提高消耗 |
| 地面非冲刺移动 | 姿态没有持续消耗时，立即按 `recovery_rate_walk` 恢复；满体力时保持不变 |
| 未冲刺且没有地面水平移动 | 姿态没有持续消耗时，等待 `recovery_delay` 后按 `recovery_rate_idle` 恢复 |
| 半蹲、蹲姿过渡、趴下或起身过渡 | 按 `stance_cost_per_sec` 和姿态倍率消耗；消耗期间不恢复 |

跳跃和俯卧翻滚各有一次性消耗。肺部受损会降低体力上限。

默认在体力耗尽时退出冲刺，恢复到 `recovery_threshold` 后可再次冲刺。`sprint_disable_below` 可设置额外的最低冲刺体力比例。体力比例低于 `breath_signal_threshold` 时触发[喘气声](PlayerAudioController.md)，恢复到阈值时停止。

## 配置位置

在角色的 `PlayerConfig → stamina_config` 中调整参数。默认玩家使用 `assets/config/player/player_config.tres` 中的内嵌资源：冲刺消耗为每秒 10 点，步行恢复为每秒 12 点，未移动 1 秒后按每秒 25 点恢复。未挂载资源时使用 `classes/player/config/stamina_config.gd` 中的默认值。
