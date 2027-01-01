extends Resource

@export_group("Wind")
## World-space X/Z direction. The vector is normalized at runtime.
@export var wind_direction := Vector2(1.0, -0.5)
## Horizontal wind speed in metres per second. Zero stops wind animation.
@export_range(0.0, 40.0, 0.1, "suffix:m/s") var wind_speed_mps := 3.58
## Lateral deflection per metre per second, as a fraction of grass height.
@export_range(0.0, 0.25, 0.005) var wind_bend_per_mps := 0.095
@export_range(0.5, 80.0, 0.1, "suffix:m") var wind_noise_scale_m := 6.0
@export_range(0.0, 0.2, 0.005) var wind_pattern_speed := 0.065

@export_group("Body Contact")
## Extra reach added to the live character's collision capsule.
@export_range(0.0, 1.0, 0.01, "suffix:m") var player_padding_m := 0.22
@export_range(0.0, 1.0, 0.01) var player_pressure := 0.85
@export_range(0.05, 1.0, 0.01, "suffix:m") var corpse_torso_radius_m := 0.42
@export_range(0.05, 1.0, 0.01, "suffix:m") var corpse_leg_radius_m := 0.28
@export_range(0.0, 1.0, 0.01) var corpse_pressure := 1.0
## Maximum horizontal bend and height reduction, as fractions of grass height.
@export_range(0.0, 1.5, 0.01) var body_side_bend := 0.75
@export_range(0.0, 1.0, 0.01) var body_height_reduction := 0.85

@export_group("Muzzle Shake")
## Peak sideways movement as a fraction of grass height. Zero disables muzzle shake.
@export_range(0.0, 0.3, 0.005) var muzzle_strength := 0.03
@export_range(0.25, 5.0, 0.05, "suffix:m") var muzzle_radius_m := 1.8
@export_range(0.04, 0.5, 0.01, "suffix:s") var muzzle_duration_s := 0.14

@export_group("Explosion")
## Time for the wave to reach the outer edge of the supplied explosion radius.
@export_range(0.01, 0.5, 0.01, "suffix:s") var explosion_travel_s := 0.12
@export_range(0.05, 1.5, 0.01, "suffix:s") var explosion_recovery_s := 0.44
@export_range(0.0, 2.0, 0.01) var explosion_side_bend := 1.05
@export_range(0.0, 1.0, 0.01) var explosion_height_reduction := 0.7
