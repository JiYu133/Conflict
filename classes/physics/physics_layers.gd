class_name PhysicsLayers
extends RefCounted

## Shared 3D physics-layer bits used by systems that must explicitly ignore
## each other. Keep these values aligned with project.godot layer names.

const NONE := 0
const WORLD := 1 << 0
const CHARACTER := 1 << 1
const DROPPED_WEAPON := 1 << 2
const SHELL_CASING := 1 << 3
const RAGDOLL := 1 << 4
const PLAYER_BODY := 1 << 5

const PLAYER_MOVEMENT := WORLD | PLAYER_BODY
const BODY_OBSTRUCTION := WORLD | PLAYER_BODY | RAGDOLL
const BALLISTIC_TARGETS := BODY_OBSTRUCTION | CHARACTER
const WEAPON_OBSTRUCTION := BODY_OBSTRUCTION | CHARACTER
const DROPPED_WEAPON_MASK := BALLISTIC_TARGETS | DROPPED_WEAPON
const RAGDOLL_DEFAULT_MASK := WORLD | RAGDOLL | DROPPED_WEAPON
