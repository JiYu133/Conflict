shader_type spatial;

render_mode depth_draw_opaque, cull_disabled;

// Shared by both grass renderers and resolved by Project Settings.
global uniform sampler2D grass_albedo : filter_linear_mipmap, repeat_disable;
global uniform sampler2D grass_gradient : filter_linear, repeat_disable;
global uniform sampler2D grass_wind_noise : filter_linear, repeat_enable;
uniform float alpha_scissor_threshold : hint_range(0.0, 1.0) = 0.3;
uniform vec4 transmission : source_color = vec4(0.737255, 0.72549, 0.0, 1.0);
uniform float grass_height = 0.6;

// Horizontal velocity in m/s, followed by the moving noise UV offset.
global uniform vec4 grass_wind;
// Wind bend per m/s, wind noise scale, body side bend and body height reduction.
global uniform vec4 grass_motion_settings;
// Radius, duration and peak deflection as a fraction of blade height.
global uniform vec3 grass_muzzle_settings;

global uniform sampler2D grass_contact_data : filter_nearest, repeat_disable;
global uniform ivec2 grass_contact_counts;
global uniform vec4 grass_contact_bounds;

// Each slot packs the world-space center and radius.
global uniform vec4 grass_explosion_0;
global uniform vec4 grass_explosion_1;
global uniform vec4 grass_explosion_2;
global uniform vec4 grass_explosion_3;
global uniform vec4 grass_explosion_strength;
global uniform vec4 grass_explosion_age;
// Travel time, recovery time, sideways bend and height reduction.
global uniform vec4 grass_explosion_settings;

const int FIRST_SHOT_TEXEL = 16;

instance uniform float camera_bend_strength : hint_range(0.0, 3.0) = 0.2;

varying float height;

vec3 apply_local_contacts(vec3 world_pos, vec3 root, float world_height, float blade_height, vec2 fallback) {
	vec3 sample_point = root + vec3(0.0, blade_height * 0.65, 0.0);
	vec2 direction = vec2(0.0);
	float pressure = 0.0;
	for (int i = 0; i < grass_contact_counts.x; i++) {
		vec4 start = texelFetch(grass_contact_data, ivec2(i * 2, 0), 0);
		vec4 end = texelFetch(grass_contact_data, ivec2(i * 2 + 1, 0), 0);
		vec3 axis = end.xyz - start.xyz;
		float along = clamp(dot(sample_point - start.xyz, axis) / max(dot(axis, axis), 0.0001), 0.0, 1.0);
		vec3 offset = sample_point - (start.xyz + along * axis);
		float distance_squared = dot(offset, offset);
		if (distance_squared < start.w * start.w) {
			float weight = end.w * (1.0 - smoothstep(start.w * 0.38, start.w, sqrt(distance_squared)));
			vec2 outward = offset.xz + fallback * 0.035;
			direction += outward * inversesqrt(max(dot(outward, outward), 0.001)) * weight;
			pressure = max(pressure, weight);
		}
	}

	world_pos.xz += direction / max(length(direction), 1.0) * world_height * grass_motion_settings.z;
	float lowering = min(max(world_pos.y - root.y, 0.0), world_height * grass_motion_settings.w);
	world_pos.y -= lowering * pressure;

	vec2 shake = vec2(0.0);
	float shot_radius = grass_muzzle_settings.x;
	for (int i = 0; i < grass_contact_counts.y; i++) {
		vec4 shot = texelFetch(grass_contact_data, ivec2(FIRST_SHOT_TEXEL + i, 0), 0);
		vec3 offset = (root - shot.xyz) * vec3(1.0, 0.65, 1.0);
		float distance_squared = dot(offset, offset);
		if (distance_squared < shot_radius * shot_radius) {
			float distance_fraction = sqrt(distance_squared) / shot_radius;
			float phase = (shot.w / max(grass_muzzle_settings.y, 0.001) - distance_fraction * 0.17) / 0.83;
			float envelope = smoothstep(0.0, 0.18, phase) * (1.0 - smoothstep(0.18, 1.0, phase));
			float weight = envelope * cos(phase * TAU * 0.75) * (1.0 - smoothstep(0.1, 1.0, distance_fraction));
			shake += offset.xz * inversesqrt(max(dot(offset.xz, offset.xz), 0.01)) * weight;
		}
	}
	world_pos.xz += shake / max(length(shake), 1.0) * world_height * grass_muzzle_settings.z * (1.0 - pressure);
	return world_pos;
}

vec3 apply_shockwaves(vec3 world_pos, vec3 root, float world_height) {
	vec4 explosions[4] = { grass_explosion_0, grass_explosion_1, grass_explosion_2, grass_explosion_3 };
	vec2 outward = vec2(0.0);
	float bend = 0.0;
	float recovery = grass_explosion_settings.y;
	float attack = min(0.045, recovery * 0.35);
	for (int i = 0; i < 4; i++) {
		float age = grass_explosion_age[i];
		if (age < 0.0) {
			continue;
		}
		vec3 from_center = root - explosions[i].xyz;
		vec3 relative = from_center / explosions[i].w;
		float radius_fraction_squared = dot(relative, relative);
		if (radius_fraction_squared >= 1.0) {
			continue;
		}
		float radius_fraction = sqrt(radius_fraction_squared);
		float wave_age = age - grass_explosion_settings.x * radius_fraction;
		float envelope = smoothstep(0.0, attack, wave_age)
			* (1.0 - smoothstep(attack, recovery, wave_age));
		float weight = grass_explosion_strength[i] * envelope
			* (1.0 - smoothstep(0.15, 1.0, radius_fraction));
		vec2 direction = from_center.xz
			* inversesqrt(max(dot(from_center.xz, from_center.xz), 0.0025));
		outward += direction * weight;
		bend += weight;
	}

	world_pos.xz += outward / max(length(outward), 1.0) * world_height * grass_explosion_settings.z;
	float lowering = min(max(world_pos.y - root.y, 0.0), world_height * grass_explosion_settings.w);
	world_pos.y -= lowering * min(bend, 1.0);
	return world_pos;
}

void vertex() {
	height = VERTEX.y;
	vec3 root = MODEL_MATRIX[3].xyz;
	vec4 world_pos = MODEL_MATRIX * vec4(VERTEX, 1.0);
	if (height > 0.0) {
		float vertical_scale = length(MODEL_MATRIX[1].xyz);
		float world_height = height * vertical_scale;
		float speed = length(grass_wind.xy);
		if (speed > 0.01 && grass_motion_settings.x > 0.0) {
			vec2 uv = root.xz / max(grass_motion_settings.y, 0.01) + grass_wind.zw;
			float gust = mix(0.22, 1.0, textureLod(grass_wind_noise, uv, 0.0).r);
			float influence = smoothstep(0.0, grass_height, height);
			vec2 wind_direction = grass_wind.xy / speed;
			world_pos.xz += wind_direction * (world_height * influence * gust * min(speed * grass_motion_settings.x, 0.75));
		}
		float ndotv = 1.0 - dot(vec3(0.0, 1.0, 0.0), normalize(INV_VIEW_MATRIX[1].xyz));
		world_pos.xz += INV_VIEW_MATRIX[1].xz * camera_bend_strength * height * ndotv;
		if (any(greaterThanEqual(grass_explosion_age, vec4(0.0)))) {
			world_pos.xyz = apply_shockwaves(world_pos.xyz, root, world_height);
		}
		if ((grass_contact_counts.x + grass_contact_counts.y) > 0
				&& all(greaterThanEqual(root.xz, grass_contact_bounds.xy))
				&& all(lessThanEqual(root.xz, grass_contact_bounds.zw))) {
			vec2 fallback = normalize(MODEL_MATRIX[0].xz);
			world_pos.xyz = apply_local_contacts(world_pos.xyz, root, world_height, grass_height * vertical_scale, fallback);
		}
	}
	VERTEX = (inverse(MODEL_MATRIX) * world_pos).xyz;
}

void fragment() {
	vec4 tex = texture(grass_albedo, UV);
	if (tex.a < alpha_scissor_threshold) {
		discard;
	}

	BACKLIGHT = transmission.rgb;
	vec4 gradient = texture(grass_gradient, vec2(height / grass_height, 0.0));
	ALBEDO = tex.rbg * gradient.rgb;
}
