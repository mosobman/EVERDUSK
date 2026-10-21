package camera

import "core:math/linalg"
import "core:math/linalg/hlsl"

Camera :: struct {
	position: [3]f32,
	orientation: linalg.Quaternionf32,
	yaw, pitch, roll: f32,
	fov, near, far, aspect: f32,
	viewport: [2]f32,
	view, projection, view_projection: hlsl.float4x4,
}

set_yaw_pitch_roll :: proc(camera: ^Camera, yaw, pitch, roll: f32) {
	camera.yaw = yaw
	camera.pitch = pitch
	camera.roll = roll
	camera.orientation = linalg.quaternion_from_pitch_yaw_roll_f32(pitch, -yaw, roll)
}

rotate :: proc(camera: ^Camera, yaw, pitch, roll: f32) {
	yaw_rotation := linalg.quaternion_angle_axis_f32(yaw, [3]f32{0, 1, 0})
	pitch_rotation := linalg.quaternion_angle_axis_f32(pitch, [3]f32{1, 0, 0})
	roll_rotation := linalg.quaternion_angle_axis_f32(roll, [3]f32{0, 0, -1})
	camera.orientation = linalg.quaternion_normalize(
		yaw_rotation * camera.orientation * pitch_rotation * roll_rotation,
	)
	euler_pitch, orientation_yaw, euler_roll :=
		linalg.pitch_yaw_roll_from_quaternion_f32(camera.orientation)
	camera.pitch = euler_pitch
	camera.roll = euler_roll
	camera.yaw = -orientation_yaw
}

local_to_world_direction :: proc(camera: ^Camera, direction: [3]f32) -> [3]f32 {
	rotation := linalg.matrix3_from_quaternion_f32(camera.orientation)
	return rotation * direction
}

update :: proc(camera: ^Camera) {
	rotation := linalg.matrix3_from_quaternion_f32(camera.orientation)
	forward := rotation * [3]f32{0, 0, -1}
	up := rotation * [3]f32{0, 1, 0}
	camera.view = hlsl.float4x4(linalg.matrix4_look_at_f32(
		hlsl.float3(camera.position),
		hlsl.float3(camera.position + forward),
		hlsl.float3(up),
	))
	camera.projection = hlsl.float4x4(linalg.matrix4_perspective_f32(
		camera.fov,
		camera.aspect,
		camera.near,
		camera.far,
	))
	camera.view_projection = camera.projection * camera.view
}

quat: linalg.Quaternionf32 = -999
rota: linalg.Matrix3f32 = 1
world_to_camera :: proc(camera: ^Camera, position: [3]f32) -> [3]f32 {
	relative := position - camera.position
	rotation := rota
	if quat != camera.orientation {
		rotation = linalg.matrix3_from_quaternion_f32(linalg.quaternion_inverse(camera.orientation))
		quat = camera.orientation
		rota = rotation
	}
	local := rotation * relative
	return {local.x, local.y, -local.z}
}
