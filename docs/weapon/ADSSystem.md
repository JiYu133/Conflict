# ADS 与双相机瞄具

ADS 改变观察和持枪姿态。弹丸以实时 `Muzzle` 的位置和轴线为发射基准，持枪姿态和枪身后坐都会影响枪口的位置与朝向。武器和配件的散布、弹药和后坐冲量参数独立于 ADS。

## 组件边界

- `BasePlayer` 负责组装：注入视角、ADS 混合值、速度和伤情稳定性；连接遮挡信号与开火门禁。
- `WeaponManager` 提供瞄准目标状态和有效 ADS 时间。`PlayerCameraController` 每帧推进过渡，并提供枪身姿态、镜头刚度、FOV 和待机播放速度共用的缓动权重。
- `SpineAimController` 使用同一权重，让站姿和蹲姿的上身前倾、持枪侧肩抬起、头部向贴腮位置移动。可在角色的 `SpineAimConfig` 调整姿态骨骼、角度和头部位移。主相机的位置继续跟随实际眼位。
- `WeaponPresentationController` 读取注入的状态与当前武器 marker，直接跟随动画右手挂点并叠加 ADS、呼吸、移动和遮挡偏移，不持有玩家或相机组件。
- 武器位置与旋转不使用追赶弹簧，每帧在手臂 IK 前直接更新。角色移动不会产生随速度累积的追赶误差。
- `WeaponObstructionDetector` 只做球体扫掠，输出连续权重，不修改武器、相机或弹药。
- `BaseWeapon` 在消耗弹药前调用注入的开火门禁；所有单发、连发和点射共用此路径。
- `IKRig` 在动画与躯干修饰器之后推进武器姿态，再让双手跟随最终握点。右手腕相对 `RightHandGrip` 的校准只在绑定时采样，避免逐帧反馈。
- `OpticRenderController` 复用一个 SubViewport 和镜内相机，双手 IK 完成后刷新镜内相机。`PlayerCameraController.refresh_weapon_pose()` 保留为兼容转发接口，同帧多次调用不重复推进呼吸和偏移状态。

## 腰射与冲刺

本地玩家腰射时，持枪控制器在动画持枪姿态上做缓慢、有限的旋转，让枪口趋向屏幕中心。呼吸、移动、惯性、遮挡和后坐仍叠加在之后，弹丸继续沿实际枪口发射。冲刺和匍匐翻滚期间减去校正，进入 ADS 时随姿态混合淡出。默认强度、角度上限及响应速度可在 `WeaponPresentationConfig` 中调整。

设置中的「开枪打断冲刺」默认关闭。开启后，成功开枪会从冲刺降为步行，松开并重新按下冲刺键即可恢复冲刺。保险、空仓或遮挡阻止击发时会继续冲刺。

## 瞄准速度与屏息

配置入口为 `assets/config/player/aim_config_default.tres`，由 `PlayerConfig.aim_config` 引用；脚本类型为 `AimConfig`。

抬枪速度沿用武器系统的时间定义：

```text
武器有效 ADS 时间 = max(WeaponConfig.ads_time + 所有配件 ads_speed_modifier 之和, 0.05 秒)
进入 ADS 的过渡时间 = 武器有效 ADS 时间 / AimConfig.raise_speed
退出 ADS 的过渡时间 = 武器有效 ADS 时间 / AimConfig.lower_speed
```

`raise_speed` 和 `lower_speed` 默认均为 1；2 表示两倍速，0.5 表示半速。配件 `ads_speed_modifier` 的单位是秒，负值缩短时间，正值延长时间。倍率只在相机推进 ADS 进度时读取，不回写武器有效时间和改装数据快照。过渡继续使用 smoothstep，武器直接应用当前混合姿态，不额外等待弹簧收敛。当前没有额外引入质量、质心或人体工学到抬枪时间的换算。

过渡中反向切换时，从当前画面权重重新缓入，过渡时长按剩余进度和新方向的倍率计算。相机位置弹簧根据当前刚度和阻尼细分时间步，避免低帧率下视点振荡并带动枪身跳动。

进入 ADS 时，站立、蹲姿、转身基础层和匍匐的 idle 逐步减速，举枪到位后暂停，放下时逐步恢复。动画树和骨骼修饰器继续工作，行走、转身腿部、匍匐移动及姿态切换继续播放。

ADS 下按住左 Alt（`hold_breath`）平滑屏息，松开后恢复呼吸；右 Alt 不触发。退出 ADS 或失去操作权后取消屏息，菜单打开时不接收屏息输入。

呼吸由独立组件生成视角空间的微小位移与旋转偏移，直接叠加到当前持枪姿态，再由已有双手 IK 跟随。`breathing_frequency_hz` 调整基础频率，`breathing_position` 调整位移幅度（米），`breathing_rotation_degrees` 调整旋转幅度（度），`hold_blend_time` 和 `release_blend_time` 调整屏息与恢复时间（秒）。它不向受击/后坐力接收器注入冲量，也不修改其刚度、阻尼或任何武器数据。屏息只收住呼吸晃动，移动惯性、遮挡收枪和后坐力仍正常生效。

## 瞄准颤栗

`AimTremorController` 读取医疗系统已有的有效疼痛、灌注、氧合和急性应激。明显疼痛、灌注或氧合下降才会逐步引出医疗颤栗。伤后应激只是轻微放大已有的医疗颤栗，轻伤通常保持稳定。对本地玩家，无遮挡的近失弹可以单独积累短时紧张，强度最高为医疗颤栗上限的 40%，随后自然退去。应激加重手抖的表现参考生理性震颤，触发阈值和幅度使用游戏自己的量表。[NINDS Tremor](https://www.ninds.nih.gov/health-information/disorders/tremor)

颤栗使用 Godot `FastNoiseLite` 的连续 Perlin 噪声，按 `ads_blend` 渐入渐出，由持枪控制器叠加到枪身，双手通过原有 IK 跟随。屏息可以稳定呼吸分量，疼痛或紧张造成的颤栗会继续。强度、噪声速度、渐入和恢复时间可在 `AimConfig` 的「瞄准颤栗」中调节。

## Marker 校准

`ADSAnchor` 定义满 ADS 时瞄具和眼位的对齐关系，局部 `-Z` 表示瞄准方向。过渡中，枪托在动画持枪姿态和瞄准姿态之间移动，枪身围绕枪托旋转。瞄准端点以当前眼位和去掉镜头后坐的视角为参考，再叠加呼吸、移动、惯性和枪身独立后坐。缺失 marker 时使用 `WeaponConfig.ads_center_offset`。

主相机优先使用头部 BoneAttachment3D 下的 `EyeAnchor` 位置，旋转仍来自视角控制器。缺失时使用原有头部偏移与眼高回退。ADS 不修改身体和手臂的可见性、渲染层或阴影设置。

按住自由观察键时，头部和主镜头可以转开，瞄准参考继续使用基础视角和原有眼位。松键后的回正偏移也只影响观察，腰射辅助和 ADS 继续以基础视角为准。

光学瞄具需要同时提供 `OpticCameraAnchor` 和 `LensSurface`。前者是镜内相机的位置与方向，后者是有 UV 的镜片网格。1x 和多倍率统一使用双相机，`optic_fov = 2 * atan(tan(main_fov / 2) / magnification)`。原有 `pixel_zoom` 设置不再参与运行时选择。

镜内相机与主场景共享 World3D，排除本地武器专用渲染层 20。机瞄不分配镜内相机，首次绑定有效光学瞄具时创建，之后复用。ADS 退出过渡结束后停止 SubViewport 更新并恢复原镜片材质。

`OpticEyeBoxConfig` 使用 ADSAnchor 作为眼睛校准点，在 OpticCameraAnchor 轴向计算横向、纵向和眼距偏离，并检查瞄准角误差。容差、软化范围和最小亮度都可在瞄具场景中配置；阴影只作用于镜片材质。

## 枪身后坐

`RecoilComponent` 根据单发冲量推进俯仰和横摆响应。持枪控制器将两轴旋转应用到枪托支点，随后双手 IK 跟随握把。`WeaponPresentationConfig.recoil_pitch_to_yaw` 控制持枪姿态中由俯仰带出的侧偏，原有横摆仍随每发冲量变化。镜头使用自己的后坐响应，枪身的瞄准参考移除了这部分镜头偏转。

同一发后坐的线冲量通过相机现有的阻尼弹簧带来短促的后移和微量下沉，模拟肩部和头部受到的震动。`CameraConfig` 可调节 `recoil_body_impulse_gain` 和 `recoil_body_max_distance`，默认后移上限为 8 毫米。枪身的瞄准参考和遮挡探测使用去掉这段镜头位移后的眼位。

俯仰冲量还会让主镜头短促侧倾，并由独立的阻尼弹簧回正。`CameraConfig.recoil_roll_gain` 控制传给镜头的比例，`recoil_max_roll_degrees` 默认限制在 0.35°。这段侧倾只作用于镜头表现。

## 遮挡

从眼睛位置沿实时枪口方向进行球体扫掠，长度至少覆盖武器及配件长度，递归排除玩家与武器子树中的碰撞 RID，并额外处理起点重叠。原始权重与平滑姿态权重任一超过阈值都会禁射。进入和退出使用独立速度；检测依赖缺失时输出零并记录一次调试信息。

## 验证

使用 Godot 4.7 执行：

```text
godot --headless --path . --fixed-fps 60 res://tests/ads_system_runner.tscn
godot --headless --path . --fixed-fps 30 res://tests/ads_system_runner.tscn
godot --headless --path . --fixed-fps 60 res://tests/ik_rig_check.tscn
godot --headless --path . --fixed-fps 60 res://tests/ai_aim_check.tscn
godot --headless --path . --fixed-fps 60 --script res://tests/force_integration_runner.gd
```

现有正式资源只有机瞄提供 ADSAnchor；光学瞄具使用实际 LensSurface、OpticCameraAnchor 后才能启用镜内画面。专项测试通过运行时安装 1x/4x 光学瞄具验证整条链路。具体美术资源的镜片 UV 和眼距仍需按模型校准。
