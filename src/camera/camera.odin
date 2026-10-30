package camera

import "core:math"
import "core:math/linalg"
import "core:math/linalg/hlsl"

// Shared coordinate contract: right-handed world space, +Y is the planet's
// nominal up axis, and the camera looks along local -Z. Render shaders consume
// the standard view-space Z<0 convention; CBT converts it to positive forward Z.
Camera :: struct {
	position: [3]f32,
	// Local-to-world rotation. Camera forward is local -Z.
	orientation: linalg.Quaternionf32,
	fov, near, aspect: f32,
	viewport: [2]f32,

	view, inverse_view: hlsl.float4x4,
	projection, inverse_projection: hlsl.float4x4,
	view_projection, inverse_view_projection: hlsl.float4x4,
	right, up, forward: [3]f32,

	// Snapshot-based invalidation also catches direct edits from the GUI.
	cache_initialized: bool,
	cached_position: [3]f32,
	cached_orientation: linalg.Quaternionf32,
	cached_fov, cached_near, cached_aspect: f32,

	auto_speed, auto_rot, flight: bool,
}

normalize_orientation :: proc(q: linalg.Quaternionf32) -> linalg.Quaternionf32 {
	length := math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
	if length <= 1e-20 {
		identity: linalg.Quaternionf32
		identity.w = 1
		return identity
	}
	normalized: linalg.Quaternionf32
	normalized.x = q.x / length
	normalized.y = q.y / length
	normalized.z = q.z / length
	normalized.w = q.w / length
	return normalized
}

set_yaw_pitch_roll :: proc(camera: ^Camera, yaw, pitch, roll: f32) {
	// This is for initial placement/reset only. Runtime rotation is quaternion-based
	// and does not reconstruct orientation from Euler angles.
	safe_yaw := yaw
	safe_pitch := pitch
	safe_roll := roll
	if safe_yaw != safe_yaw do safe_yaw = 0
	if safe_pitch != safe_pitch do safe_pitch = 0
	if safe_roll != safe_roll do safe_roll = 0
	safe_pitch = clamp(safe_pitch, hlsl.radians(f32(-89.0)), hlsl.radians(f32(89.0)))

	yaw_rotation := linalg.quaternion_angle_axis_f32(-safe_yaw, [3]f32{0, 1, 0})
	pitch_rotation := linalg.quaternion_angle_axis_f32(safe_pitch, [3]f32{1, 0, 0})
	roll_rotation := linalg.quaternion_angle_axis_f32(-safe_roll, [3]f32{0, 0, 1})
	camera.orientation = normalize_orientation(yaw_rotation * pitch_rotation * roll_rotation)
}

rotate :: proc(camera: ^Camera, yaw_delta, pitch_delta, roll_delta: f32) {
	if yaw_delta == 0 && pitch_delta == 0 && roll_delta == 0 do return

	// Apply all increments about the camera's current local axes. This permits
	// unrestricted yaw, pitch, and roll without Euler-angle gimbal lock.
	yaw_rotation := linalg.quaternion_angle_axis_f32(-yaw_delta, [3]f32{0, 1, 0})
	pitch_rotation := linalg.quaternion_angle_axis_f32(pitch_delta, [3]f32{1, 0, 0})
	roll_rotation := linalg.quaternion_angle_axis_f32(-roll_delta, [3]f32{0, 0, 1})
	camera.orientation = normalize_orientation(
		camera.orientation * yaw_rotation * pitch_rotation * roll_rotation,
	)
}

local_to_world_direction :: proc(camera: ^Camera, direction: [3]f32) -> [3]f32 {
	return camera.right*direction.x + camera.up*direction.y - camera.forward*direction.z
}

camera_basis :: proc(camera: ^Camera) -> (right, up, forward: [3]f32) {
	return camera.right, camera.up, camera.forward
}

make_reverse_z_infinite_projection :: proc(fov_y, aspect, near: f32) -> hlsl.float4x4 {
	// Right-handed camera space (-Z forward), clip-space depth [0, 1].
	// For view-space z < 0, depth = near / -z. The far plane is at infinity.
	cot_half_fov := linalg.cos(fov_y * 0.5) / linalg.sin(fov_y * 0.5)
	p := hlsl.float4x4(0.0)
	p[0, 0] = cot_half_fov / aspect
	p[1, 1] = cot_half_fov
	p[2, 3] = near
	p[3, 2] = -1.0
	return p
}

update :: proc(camera: ^Camera) {
	// Protect projection construction from invalid GUI values.
	camera.fov = clamp(camera.fov, hlsl.radians(f32(1.0)), hlsl.radians(f32(179.0)))
	camera.near = max(camera.near, 0.00001)
	camera.aspect = max(camera.aspect, 0.00001)

	position_changed := !camera.cache_initialized ||
		camera.position.x != camera.cached_position.x ||
		camera.position.y != camera.cached_position.y ||
		camera.position.z != camera.cached_position.z
	orientation_changed := !camera.cache_initialized ||
		camera.orientation.x != camera.cached_orientation.x ||
		camera.orientation.y != camera.cached_orientation.y ||
		camera.orientation.z != camera.cached_orientation.z ||
		camera.orientation.w != camera.cached_orientation.w
	projection_changed := !camera.cache_initialized ||
		camera.fov != camera.cached_fov ||
		camera.near != camera.cached_near ||
		camera.aspect != camera.cached_aspect

	if orientation_changed {
		rotation := hlsl.float4x4(linalg.matrix4_from_quaternion_f32(camera.orientation))
		right4 := rotation * hlsl.float4{1, 0, 0, 0}
		up4 := rotation * hlsl.float4{0, 1, 0, 0}
		forward4 := rotation * hlsl.float4{0, 0, -1, 0}
		camera.right = linalg.normalize([3]f32{right4.x, right4.y, right4.z})
		camera.up = linalg.normalize([3]f32{up4.x, up4.y, up4.z})
		camera.forward = linalg.normalize([3]f32{forward4.x, forward4.y, forward4.z})
	}

	view_changed := position_changed || orientation_changed
	if view_changed {
		camera.view = hlsl.float4x4(linalg.matrix4_look_at_from_fru_f32(
			camera.position,
			camera.forward,
			camera.right,
			camera.up,
			true,
		))
		camera.inverse_view = linalg.matrix4_inverse(camera.view)
	}

	if projection_changed {
		camera.projection = make_reverse_z_infinite_projection(camera.fov, camera.aspect, camera.near)
		camera.inverse_projection = linalg.matrix4_inverse(camera.projection)
	}

	if view_changed || projection_changed {
		camera.view_projection = camera.projection * camera.view
		camera.inverse_view_projection = camera.inverse_view * camera.inverse_projection
	}

	camera.cached_position = camera.position
	camera.cached_orientation = camera.orientation
	camera.cached_fov = camera.fov
	camera.cached_near = camera.near
	camera.cached_aspect = camera.aspect
	camera.cache_initialized = true
}

world_to_camera :: proc(camera: ^Camera, position: [3]f32) -> [3]f32 {
	camera_position := camera.view * hlsl.float4{position.x, position.y, position.z, 1}
	// CBT's clipping code uses positive distance along the camera's forward axis.
	return {camera_position.x, camera_position.y, -camera_position.z}
}
