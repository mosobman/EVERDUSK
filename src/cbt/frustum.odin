package cbt

import "core:math/linalg"
import sdl "vendor:sdl3"


Frustum :: struct {
	position: Vec2,
	fov, near, far: f32,
	yaw: f32,
}
frustum := Frustum{{0,0}, linalg.to_radians(f32(50.0)), 1.0, 1000.0, linalg.PI/4.0}

move_frustum :: proc(f: ^Frustum, time: f32, pos_amp: Vec2, freq: Vec2) {
	t := linalg.mod(time, linalg.TAU)
	fx := (-linalg.sin(t * freq.x) * (t/linalg.TAU + 1.0)) - 1.0
	fy := linalg.sin(t * freq.y)
	f.position.x = fx * pos_amp.x
	f.position.y = fy * pos_amp.y
}

get_corners :: proc(frustum: ^Frustum) -> (nl,nr,fl,fr: Vec2) {
	half_fov := frustum.fov * 0.5

	forward := Vec2{
	    linalg.cos(frustum.yaw),
	    linalg.sin(frustum.yaw),
	}
	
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
    v: sdl.Vertex
    v.position = cast(sdl.FPoint)p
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

tri_in_frustum :: proc(frustum: ^Frustum, a,b,c: Vec2) -> (inside: bool, near_distance: f32) {
    nl, nr, fl, fr := get_corners(frustum)

    frustum_edges := [4][2]Vec2{
        {nl, nr},
        {nr, fr},
        {fr, fl},
        {fl, nl},
    }
    tri_edges := [3][2]Vec2{
        {a, b},
        {b, c},
        {c, a},
    }

    for fe in frustum_edges {
        for te in tri_edges {
            if seg_intersect(fe[0], fe[1], te[0], te[1]) {
                return true, nearest_near_distance(frustum, a, b, c)
            }
        }
    }

    if point_in_quad(a, nl, nr, fr, fl) &&
       point_in_quad(b, nl, nr, fr, fl) &&
       point_in_quad(c, nl, nr, fr, fl) {
        return true, nearest_near_distance(frustum, a, b, c)
    }

    if point_in_tri(nl, a, b, c) &&
       point_in_tri(nr, a, b, c) &&
       point_in_tri(fl, a, b, c) &&
       point_in_tri(fr, a, b, c) {
        return true, nearest_near_distance(frustum, a, b, c)
    }

    return false, 0
}

nearest_near_distance :: proc(frustum: ^Frustum, a,b,c: Vec2) -> f32 {
    d0 := near_plane_distance(frustum, a)
    d1 := near_plane_distance(frustum, b)
    d2 := near_plane_distance(frustum, c)

    d := d0
    if d1 < d do d = d1
    if d2 < d do d = d2

    return d
}

near_plane_distance :: proc(frustum: ^Frustum, p: Vec2) -> f32 {
    forward := Vec2 { linalg.cos(frustum.yaw), linalg.sin(frustum.yaw) }
    return linalg.dot(p - frustum.position, forward) - frustum.near
}

point_in_quad :: proc(p, a,b,c,d: Vec2) -> bool {
    return point_in_tri(p, a,b,c) || point_in_tri(p, a,c,d)
}
