package camera

import "core:math/linalg"
import "core:math/linalg/hlsl"

Plane :: struct {
	normal: hlsl.float3,
	distance: f32,
}

Frustum :: struct {
	// Infinite far plane: left, right, bottom, top, near.
	planes: [5]Plane,
	camera: ^Camera,
}

Camera_Point :: struct {
	x, y, z: f32,
}

MAX_CLIPPED_TRIANGLE_VERTICES :: 20

frustum_from_camera :: proc(camera: ^Camera) -> Frustum {
	right := hlsl.float3(camera.right)
	up := hlsl.float3(camera.up)
	forward := hlsl.float3(camera.forward)
	tan_y := linalg.sin(camera.fov*0.5) / linalg.cos(camera.fov*0.5)
	tan_x := tan_y * camera.aspect
	position := hlsl.float3(camera.position)

	left_normal := hlsl.normalize(right + forward*tan_x)
	right_normal := hlsl.normalize(-right + forward*tan_x)
	bottom_normal := hlsl.normalize(up + forward*tan_y)
	top_normal := hlsl.normalize(-up + forward*tan_y)

	return {
		planes = {
			{left_normal, -hlsl.dot_float3(left_normal, position)},
			{right_normal, -hlsl.dot_float3(right_normal, position)},
			{bottom_normal, -hlsl.dot_float3(bottom_normal, position)},
			{top_normal, -hlsl.dot_float3(top_normal, position)},
			{forward, -hlsl.dot_float3(forward, position) - camera.near},
		},
		camera = camera,
	}
}

plane_distance :: proc(plane: Plane, point: hlsl.float3) -> f32 {
	return hlsl.dot_float3(plane.normal, point) + plane.distance
}

to_camera_space :: proc(frustum: ^Frustum, point: [3]f32) -> Camera_Point {
	p := world_to_camera(frustum.camera, point)
	return {p.x, p.y, p.z}
}

camera_plane_distance :: #force_inline proc "contextless" (
	point: Camera_Point,
	plane: int,
	tan_half_fov_x, tan_half_fov_y, near: f32,
) -> f32 {
	switch plane {
	case 0: return point.x + point.z*tan_half_fov_x
	case 1: return point.z*tan_half_fov_x - point.x
	case 2: return point.y + point.z*tan_half_fov_y
	case 3: return point.z*tan_half_fov_y - point.y
	case 4: return point.z - near
	}
	return -1
}

clip_triangle :: proc(frustum: ^Frustum, triangle: [3]Camera_Point) -> (
	visible: [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point,
	visible_count: int,
	ok: bool,
) {
	camera := frustum.camera
	tan_y := linalg.sin(camera.fov*0.5) / linalg.cos(camera.fov*0.5)
	tan_x := tan_y * camera.aspect
	points: [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point
	for i in 0..<3 do points[i] = triangle[i]
	point_count := 3

	for plane in 0..<5 {
		clipped: [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point
		clipped_count := 0
		for i in 0..<point_count {
			current := points[i]
			previous := points[(i+point_count-1)%point_count]
			current_distance := camera_plane_distance(current, plane, tan_x, tan_y, camera.near)
			previous_distance := camera_plane_distance(previous, plane, tan_x, tan_y, camera.near)
			current_inside := current_distance >= 0
			previous_inside := previous_distance >= 0
			if current_inside != previous_inside {
				if clipped_count >= MAX_CLIPPED_TRIANGLE_VERTICES do return visible, 0, false
				t := previous_distance / (previous_distance-current_distance)
				clipped[clipped_count] = {
					previous.x + (current.x-previous.x)*t,
					previous.y + (current.y-previous.y)*t,
					previous.z + (current.z-previous.z)*t,
				}
				clipped_count += 1
			}
			if current_inside {
				if clipped_count >= MAX_CLIPPED_TRIANGLE_VERTICES do return visible, 0, false
				clipped[clipped_count] = current
				clipped_count += 1
			}
		}
		points = clipped
		point_count = clipped_count
		if point_count == 0 do return visible, 0, true
	}
	copy(visible[:point_count], points[:point_count])
	return visible, point_count, true
}

clip_segment :: proc(
	frustum: ^Frustum,
	a, b: Camera_Point,
) -> (clipped_a, clipped_b: Camera_Point, visible: bool) {
	camera := frustum.camera
	tan_y := linalg.sin(camera.fov*0.5) / linalg.cos(camera.fov*0.5)
	tan_x := tan_y * camera.aspect
	clipped_a, clipped_b = a, b
	for plane in 0..<5 {
		a_distance := camera_plane_distance(clipped_a, plane, tan_x, tan_y, camera.near)
		b_distance := camera_plane_distance(clipped_b, plane, tan_x, tan_y, camera.near)
		if a_distance < 0 && b_distance < 0 do return
		if (a_distance < 0) != (b_distance < 0) {
			t := a_distance / (a_distance-b_distance)
			point := Camera_Point{
				clipped_a.x + (clipped_b.x-clipped_a.x)*t,
				clipped_a.y + (clipped_b.y-clipped_a.y)*t,
				clipped_a.z + (clipped_b.z-clipped_a.z)*t,
			}
			if a_distance < 0 do clipped_a = point
			else do clipped_b = point
		}
	}
	return clipped_a, clipped_b, true
}

project :: proc(frustum: ^Frustum, point: Camera_Point) -> [2]f32 {
	camera := frustum.camera
	tan_y := linalg.sin(camera.fov*0.5) / linalg.cos(camera.fov*0.5)
	tan_x := tan_y * camera.aspect
	return {
		(point.x/(point.z*tan_x)*0.5 + 0.5) * camera.viewport.x,
		(0.5 - point.y/(point.z*tan_y)*0.5) * camera.viewport.y,
	}
}

is_backfacing :: proc(frustum: ^Frustum, a, b, c: Camera_Point) -> bool {
	_ = frustum
	ab := [3]f32{b.x-a.x, b.y-a.y, b.z-a.z}
	ac := [3]f32{c.x-a.x, c.y-a.y, c.z-a.z}
	normal := linalg.cross(ab, ac)
	centroid := [3]f32{
		(a.x+b.x+c.x)/3.0,
		(a.y+b.y+c.y)/3.0,
		(a.z+b.z+c.z)/3.0,
	}
	// CBT's source face loops are inward-wound, while compact_mesh reverses the
	// order for outward-facing render indices. In positive-forward camera space,
	// a visible near-side source triangle has an inward normal pointing along the
	// camera-to-triangle vector, so dot(normal, centroid) is positive. Negative
	// means the triangle is back-facing. Camera_Point uses +Z forward.
	return linalg.dot(normal, centroid) <= 0
}

triangle_far_outside :: proc(frustum: ^Frustum, triangle: [3]Camera_Point) -> bool {
	camera := frustum.camera
	tan_y := linalg.sin(camera.fov*0.5) / linalg.cos(camera.fov*0.5)
	tan_x := tan_y * camera.aspect
	for plane in 0..<5 {
		all_outside := true
		for point in triangle {
			if camera_plane_distance(point, plane, tan_x, tan_y, camera.near) >= 0 {
				all_outside = false
				break
			}
		}
		if all_outside do return true
	}
	return false
}

max_projected_edge :: proc(frustum: ^Frustum, triangle: [3]Camera_Point) -> f32 {
	max_edge: f32
	for i in 0..<3 {
		a, b, visible := clip_segment(frustum, triangle[i], triangle[(i+1)%3])
		if visible {
			edge := project(frustum, b) - project(frustum, a)
			max_edge = max(max_edge, linalg.length(edge))
		}
	}
	return max_edge
}

projected_area :: proc(frustum: ^Frustum, polygon: []Camera_Point) -> f32 {
	if len(polygon) < 3 do return 0
	area: f32
	for i in 0..<len(polygon) {
		current := project(frustum, polygon[i])
		next := project(frustum, polygon[(i+1)%len(polygon)])
		area += current.x*next.y - next.x*current.y
	}
	return abs(area)*0.5
}
