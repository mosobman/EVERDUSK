package cbt

import "core:math/linalg"
import sdl "vendor:sdl3"


Frustum :: struct {
	position: Vec2,
	height: f32,
	fov, near, far: f32,
	aspect: f32,
	viewport: Vec2,
	pitch, yaw: f32,
	coordinate_scale: [3]f32,
}
frustum := Frustum{
	position = {0,0},
	fov = linalg.to_radians(f32(50.0)),
	near = 1.0,
	far = 1000.0,
	aspect = f32(WIDTH)/f32(HEIGHT),
	viewport = {f32(WIDTH), f32(HEIGHT)},
	coordinate_scale = {1,1,1},
	yaw = linalg.PI/4.0,
}

Camera_Point :: struct {
	x, y, z: f32,
}
MAX_CLIPPED_TRIANGLE_VERTICES :: 20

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
	v := Vertex{position={p.x, 0, p.y}}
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

frustum_to_camera_space :: proc(frustum: ^Frustum, p: [3]f32) -> Camera_Point {
	pitch_cos := linalg.cos(frustum.pitch)
	pitch_sin := linalg.sin(frustum.pitch)
	yaw_cos := linalg.cos(frustum.yaw)
	yaw_sin := linalg.sin(frustum.yaw)
	relative_x := p.x*frustum.coordinate_scale.x - frustum.position.x
	relative_z := p.z*frustum.coordinate_scale.z - frustum.position.y
	forward_ground := relative_x*yaw_cos + relative_z*yaw_sin
	right := relative_x*yaw_sin - relative_z*yaw_cos
	relative_height := p.y*frustum.coordinate_scale.y - frustum.height
	return {
		x = right,
		y = -pitch_sin*forward_ground + relative_height*pitch_cos,
		z = pitch_cos*forward_ground + relative_height*pitch_sin,
	}
}

tri_in_frustum :: proc(frustum: ^Frustum, a,b,c: [3]f32) -> (inside: bool, near_distance: f32) {
	tan_half_fov_y := linalg.sin(frustum.fov*0.5) / linalg.cos(frustum.fov*0.5)
	tan_half_fov_x := tan_half_fov_y * frustum.aspect

	points: [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point
	points[0] = frustum_to_camera_space(frustum, a)
	points[1] = frustum_to_camera_space(frustum, b)
	points[2] = frustum_to_camera_space(frustum, c)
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

clip_triangle_to_frustum :: proc(frustum: ^Frustum, triangle: [3]Camera_Point) -> (
	visible: [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point,
	visible_count: int,
	ok: bool,
) {
	tan_half_fov_y := linalg.sin(frustum.fov*0.5) / linalg.cos(frustum.fov*0.5)
	tan_half_fov_x := tan_half_fov_y * frustum.aspect
	points := [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point{}
	for i in 0..<3 {
		points[i] = triangle[i]
	}
	point_count := 3
	all_inside := true

	for plane in 0..<6 {
		for i in 0..<point_count {
			if frustum_plane_distance(
				points[i], plane, tan_half_fov_x, tan_half_fov_y, frustum.near, frustum.far,
			) < 0 {
				all_inside = false
				break
			}
		}
		if !all_inside do break
	}
	if all_inside {
		copy(visible[:], points[:point_count])
		return visible, point_count, true
	}

	for plane in 0..<6 {
		clipped: [MAX_CLIPPED_TRIANGLE_VERTICES]Camera_Point
		clipped_count := 0
		for i in 0..<point_count {
			current := points[i]
			previous := points[(i+point_count-1)%point_count]
			current_distance := frustum_plane_distance(
				current, plane, tan_half_fov_x, tan_half_fov_y, frustum.near, frustum.far,
			)
			previous_distance := frustum_plane_distance(
				previous, plane, tan_half_fov_x, tan_half_fov_y, frustum.near, frustum.far,
			)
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

	copy(visible[:], points[:point_count])
	return visible, point_count, true
}

clip_frustum_segment :: proc(frustum: ^Frustum, a, b: Camera_Point) -> (
	clipped_a, clipped_b: Camera_Point,
	visible: bool,
) {
	tan_half_fov_y := linalg.sin(frustum.fov*0.5) / linalg.cos(frustum.fov*0.5)
	tan_half_fov_x := tan_half_fov_y * frustum.aspect
	clipped_a, clipped_b = a, b

	for plane in 0..<6 {
		a_distance := frustum_plane_distance(
			clipped_a, plane, tan_half_fov_x, tan_half_fov_y, frustum.near, frustum.far,
		)
		b_distance := frustum_plane_distance(
			clipped_b, plane, tan_half_fov_x, tan_half_fov_y, frustum.near, frustum.far,
		)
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

project_camera_point :: proc(frustum: ^Frustum, point: Camera_Point) -> Vec2 {
	tan_half_fov_y := linalg.sin(frustum.fov*0.5) / linalg.cos(frustum.fov*0.5)
	tan_half_fov_x := tan_half_fov_y * frustum.aspect
	return {
		(point.x/(point.z*tan_half_fov_x)*0.5 + 0.5) * frustum.viewport.x,
		(0.5 - point.y/(point.z*tan_half_fov_y)*0.5) * frustum.viewport.y,
	}
}

triangle_max_projected_edge :: proc(frustum: ^Frustum, triangle: [3]Camera_Point) -> f32 {
	max_edge_pixels: f32
	for i in 0..<3 {
		a, b, visible := clip_frustum_segment(frustum, triangle[i], triangle[(i+1)%3])
		if visible {
			edge := project_camera_point(frustum, b) - project_camera_point(frustum, a)
			max_edge_pixels = max(max_edge_pixels, linalg.length(edge))
		}
	}
	return max_edge_pixels
}

projected_polygon_area :: proc(frustum: ^Frustum, polygon: []Camera_Point) -> f32 {
	if len(polygon) < 3 do return 0
	area: f32
	for i in 0..<len(polygon) {
		current := project_camera_point(frustum, polygon[i])
		next := project_camera_point(frustum, polygon[(i+1)%len(polygon)])
		area += current.x*next.y - next.x*current.y
	}
	return abs(area)*0.5
}

point_in_quad :: proc(p, a,b,c,d: Vec2) -> bool {
	return point_in_tri(p, a,b,c) || point_in_tri(p, a,c,d)
}
