package cbt

import "core:math/linalg"
import sdl "vendor:sdl3"


Frustum :: struct {
	position: Vec2,
	height: f32,
	fov, near, far: f32,
	aspect: f32,
	pitch, yaw: f32,
}
frustum := Frustum{
	position = {0,0},
	fov = linalg.to_radians(f32(50.0)),
	near = 1.0,
	far = 1000.0,
	aspect = f32(WIDTH)/f32(HEIGHT),
	yaw = linalg.PI/4.0,
}

Camera_Point :: struct {
	x, y, z: f32,
}
MAX_CLIPPED_TRIANGLE_VERTICES :: 16

move_frustum :: proc(f: ^Frustum, time: f32, pos_amp: Vec2, freq: Vec2) {
	t := linalg.mod(time, linalg.TAU)
	fx := (-linalg.sin(t * freq.x) * (t/linalg.TAU + 1.0)) - 1.0
	fy := linalg.sin(t * freq.y)
	f.position.x = fx * pos_amp.x
	f.position.y = fy * pos_amp.y
}

get_corners :: proc(frustum: ^Frustum) -> (nl,nr,fl,fr: Vec2) {
	half_fov := frustum.fov * 0.5

	//forward := Vec2{
	//	linalg.cos(frustum.yaw),
	//	linalg.sin(frustum.yaw),
	//}
	
	left_dir := Vec2{
		linalg.cos(frustum.yaw - half_fov),
		linalg.sin(frustum.yaw - half_fov),
	}
	
	right_dir := Vec2{
		linalg.cos(frustum.yaw + half_fov),
		linalg.sin(frustum.yaw + half_fov),
	}
	
	nl = frustum.position + left_dir  * frustum.near
	nr = frustum.position + right_dir * frustum.near
	fl = frustum.position + left_dir  * frustum.far
	fr = frustum.position + right_dir * frustum.far
	return
}

render_frustum :: proc(renderer: ^sdl.Renderer, frustum: ^Frustum) {
	near_left, near_right, far_left, far_right := get_corners(frustum)
	
	//render_line(renderer, ctx, V(frustum.position), V(near_left))
	//render_line(renderer, ctx, V(frustum.position), V(near_right))
	
	render_line(renderer, ctx, V(near_left),  V(far_left))
	render_line(renderer, ctx, V(near_right), V(far_right))
	
	render_line(renderer, ctx, V(near_left),  V(near_right))
	render_line(renderer, ctx, V(far_left),   V(far_right))
	
	v := V(frustum.position)
	render_box(renderer, &v)
}

V :: proc(p: Vec2) -> sdl.Vertex {
	v := CBTVertex{position={p.x, 0, p.y}}
	return transform_vertex(v)
}



orient :: #force_inline proc(a, b, c: Vec2) -> f32 {
	return linalg.cross(b-a,c-a)
}

point_in_tri :: proc(p, a, b, c: Vec2) -> bool {
	o1 := orient(a,b,p)
	o2 := orient(b,c,p)
	o3 := orient(c,a,p)

	has_neg := (o1 < 0) || (o2 < 0) || (o3 < 0)
	has_pos := (o1 > 0) || (o2 > 0) || (o3 > 0)

	return !(has_neg && has_pos)
}

seg_intersect :: proc(p1, p2, q1, q2: Vec2) -> bool {
	return orient(p1,p2,q1)*orient(p1,p2,q2) < 0 && orient(q1,q2,p1)*orient(q1,q2,p2) < 0
}

intersects_frustum_edges :: proc(a, b, c: Vec2) -> bool {
	nl,nr,fl,fr := get_corners(&frustum)
	return intersects_or_contained(nl,nr, a,b,c) || intersects_or_contained(nr,fr, a,b,c) || intersects_or_contained(fr,fl, a,b,c) || intersects_or_contained(fl,nl, a,b,c)
}

intersects_or_contained :: proc(
	A, B: Vec2,
	C0, C1, C2: Vec2,
) -> bool {
	tri_edges := [3][2]Vec2{
		{C0, C1},
		{C1, C2},
		{C2, C0},
	}

	for e in tri_edges {
		if seg_intersect(A, B, e[0], e[1]) {
			return true
		}
	}

	if point_in_tri(A, C0, C1, C2) || point_in_tri(B, C0, C1, C2) {
		return true
	}

	return false
}

tri_in_frustum :: proc(frustum: ^Frustum, a,b,c: [3]f32) -> (inside: bool, near_distance: f32) {
	pitch_cos := linalg.cos(frustum.pitch)
	pitch_sin := linalg.sin(frustum.pitch)
	yaw_cos := linalg.cos(frustum.yaw)
	yaw_sin := linalg.sin(frustum.yaw)
	tan_half_fov_y := linalg.sin(frustum.fov*0.5) / linalg.cos(frustum.fov*0.5)
	tan_half_fov_x := tan_half_fov_y * frustum.aspect

	to_camera_space :: proc(p: [3]f32, frustum: ^Frustum, pitch_cos, pitch_sin, yaw_cos, yaw_sin: f32) -> Camera_Point {
		relative_x := p.x - frustum.position.x
		relative_z := p.z - frustum.position.y
		forward_ground := relative_x*yaw_cos + relative_z*yaw_sin
		right := relative_x*yaw_sin - relative_z*yaw_cos
		relative_height := p.y - frustum.height
		return {
			x = right,
			y = -pitch_sin*forward_ground + relative_height*pitch_cos,
			z = pitch_cos*forward_ground + relative_height*pitch_sin,
		}
	}

	points: [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point
	points[0] = to_camera_space(a, frustum, pitch_cos, pitch_sin, yaw_cos, yaw_sin)
	points[1] = to_camera_space(b, frustum, pitch_cos, pitch_sin, yaw_cos, yaw_sin)
	points[2] = to_camera_space(c, frustum, pitch_cos, pitch_sin, yaw_cos, yaw_sin)
	point_count := 3

	for plane in 0..<6 {
		clipped: [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point
		clipped_count := 0
		for i in 0..<point_count {
			current := points[i]
			previous := points[(i+point_count-1)%point_count]
			current_distance := frustum_plane_distance(current, plane, tan_half_fov_x, tan_half_fov_y, frustum.near, frustum.far)
			previous_distance := frustum_plane_distance(previous, plane, tan_half_fov_x, tan_half_fov_y, frustum.near, frustum.far)
			current_inside := current_distance >= 0
			previous_inside := previous_distance >= 0

			if current_inside != previous_inside {
				if clipped_count >= MAX_CLIPPED_TRIANGLE_VERTICES do return false, 0
				t := previous_distance / (previous_distance-current_distance)
				clipped[clipped_count] = {
					x = previous.x + (current.x-previous.x)*t,
					y = previous.y + (current.y-previous.y)*t,
					z = previous.z + (current.z-previous.z)*t,
				}
				clipped_count += 1
			}
			if current_inside {
				if clipped_count >= MAX_CLIPPED_TRIANGLE_VERTICES do return false, 0
				clipped[clipped_count] = current
				clipped_count += 1
			}
		}

		points = clipped
		point_count = clipped_count
		if point_count == 0 do return false, 0
	}

	nearest_depth := points[0].z
	for i in 1..<point_count {
		nearest_depth = min(nearest_depth, points[i].z)
	}
	return true, max(0, nearest_depth-frustum.near)
}

frustum_plane_distance :: proc(
	p: Camera_Point,
	plane: int,
	tan_half_fov_x, tan_half_fov_y, near, far: f32,
) -> f32 {
	switch plane {
	case 0: return p.x + p.z*tan_half_fov_x
	case 1: return p.z*tan_half_fov_x - p.x
	case 2: return p.y + p.z*tan_half_fov_y
	case 3: return p.z*tan_half_fov_y - p.y
	case 4: return p.z - near
	case 5: return far - p.z
	}
	return -1
}

point_in_quad :: proc(p, a,b,c,d: Vec2) -> bool {
	return point_in_tri(p, a,b,c) || point_in_tri(p, a,c,d)
}
