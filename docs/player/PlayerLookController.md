# PlayerLookController

`PlayerLookController` owns player view input and keeps it separate from camera placement and body turning.

## Behavior

- Normal mouse input changes the base view. While airborne, it never synchronizes the body yaw.
- Standing, walking, and sprinting use the same horizontal sensitivity rule. View motion beyond `turn_trigger_angle_degrees` uses 80% of normal sensitivity and can continue past the threshold. The default player resource sets the threshold to 50°.
- Local standing, walking, and sprinting preserve the signed view-to-body yaw difference across 180°. A 190° flick to the left makes the body follow to the left.
- During local standing/crouched locomotion, `PlayerTurnController` updates body yaw in physics frames. The body follows the base view with a limited bias toward horizontal travel. Sprinting uses a smaller bias, and the travel bias fades as the direction approaches the rear sector.
- As the view-to-body offset grows, the turn controller fades out the travel bias and raises the turn speed and acceleration limits. It reaches full view follow at 35° when walking and 20° when sprinting with the default configuration.
- `SpineAimController` limits procedural yaw while moving and blends it out as the sprint pose takes over. It caps the final head yaw relative to the upper chest after aligning to the muzzle or ADS target. Free look temporarily allows a larger head yaw range.
- Holding `free_look` (default: middle mouse button) changes only a temporary visual offset.
- Temporary free-look yaw is limited by `MovementConfig.turn_view_limit_degrees`.
- Releasing `free_look` smoothly returns the temporary yaw and pitch offsets to zero.
- `PlayerTurnController` reads the base view yaw, so free look cannot trigger an unwanted turn.

## Body turning

`PlayerTurnController` uses the base view, horizontal motion, and stance to update body yaw on physics frames. It follows the clip progress supplied by `PlayerAnimationController` during authored turns and handles yaw transitions after landing or returning to locomotion. `PlayerCameraController` samples the resulting head pose.

On the ground, a local in-place turn limits the yaw applied by each animation frame to the current remaining view offset. During locomotion, the controller clears residual yaw velocity when the target changes sides and limits each step to the remaining angle to the blended turn target.

Starting a prone roll or entering a ragdoll state cancels an active body turn and its pending yaw blend. Model unload clears the same state before a new skeleton is attached.

## Related configuration

| Configuration | Meaning |
| --- | --- |
| `MovementConfig.turn_trigger_angle_degrees` | Threshold for the ground sensitivity reduction and for starting an eligible in-place turn. |
| `MovementConfig.turn_view_limit_degrees` | Yaw offset limit in states with a view clamp, including free look. |
| `MovementConfig.moving_forced_turn_angle_degrees` | View-to-body offset at which walking body alignment fully favors the base view. |
| `MovementConfig.sprint_forced_turn_angle_degrees` | Equivalent offset for sprinting. |
| `MovementConfig.moving_forced_turn_speed_degrees` | Body turn speed limit during realignment when it exceeds the normal gait limit. |
| `MovementConfig.moving_body_velocity_yaw_threshold_degrees` | Velocity-to-view angle at which the travel bias reaches zero. |
| `SpineAimConfig.max_look_yaw_degrees` | Maximum horizontal rotation distributed across the aiming bones. |
| `SpineAimConfig.moving_max_look_yaw_degrees` | Maximum aim yaw during grounded movement when lower than the standing limit. |
| `SpineAimConfig.max_head_yaw_degrees` | Final head yaw limit relative to the configured reference bone. |
| `SpineAimConfig.max_free_look_head_yaw_degrees` | Maximum head yaw while applying a free-look offset. |
| `SpineAimConfig.bone_names` | Normal aiming spine/neck bones; these can affect the weapon pose. |
| `SpineAimConfig.bone_weights` | Normal aiming weights corresponding to `bone_names`. |
| `SpineAimConfig.free_look_bone_names` | Free-look-only bones; default is `Head`, so free look cannot change the gun direction. |
| `SpineAimConfig.free_look_bone_weights` | Free-look weights corresponding to `free_look_bone_names`. |
