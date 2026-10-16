package cbt

import sdl "vendor:sdl3"
import "core:math/linalg"


Vec2 :: [2]f32
Camera2D :: struct {
	offset: Vec2,
	zoom: f32,
}
camera := Camera2D{offset={0,0}, zoom=1.0}
dragging := false

screen_to_world :: proc(p: Vec2) -> Vec2 {
	return camera.offset+{WIDTH,HEIGHT}/2.0 + ((p - {WIDTH,HEIGHT}/2.0) / camera.zoom)
}
world_to_screen :: proc(p: Vec2) -> Vec2 {
	return (p+camera.offset-{WIDTH,HEIGHT}/2.0) * camera.zoom + {WIDTH,HEIGHT}/2.0
}
transform_vertex :: proc(v: CBTVertex) -> sdl.Vertex {
	out: sdl.Vertex
	out.position = cast(sdl.FPoint)world_to_screen({v.position.x, v.position.z})
	out.color = v.color
	return out
}




render :: proc(renderer: ^sdl.Renderer, ctx: ^Context) {
	if ctx.wireframe {
		for I in 0..<ctx.triangles.levels[0].slots[0] {
			i := to_index(bin_to_slot(&ctx.triangles, I))
			render_triangle_frame(renderer, &ctx.triangles.data[i])
		}
	} else {
		render_triangles(renderer, ctx)
	}
	for I in 0..<ctx.triangles.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.triangles, I))
		render_neighbour(renderer, ctx, &ctx.triangles.data[i],i, ctx.mode)
	}
	if ctx.mode != .None {
		sdl.SetRenderDrawColor(renderer, 115, 135, 155, 60)
		for I in 0..<ctx.vertices.levels[0].slots[0] {
			i := to_index(bin_to_slot(&ctx.vertices, I))
			V := transform_vertex(ctx.vertices.data[i])
			render_box(renderer, &V)
		}
	}
	sdl.SetRenderDrawColor(renderer, 255, 255, 255, 220)
	render_frustum(renderer, &frustum)
}
render_triangle :: proc(renderer: ^sdl.Renderer, tri: ^Triangle) {
	C := transform_vertex(ctx.vertices.data[tri.corner])
	L := transform_vertex(ctx.vertices.data[tri.left])
	R := transform_vertex(ctx.vertices.data[tri.right])
	v := []sdl.Vertex{C,L,R}
	sdl.RenderGeometry(renderer, nil, raw_data(v), 3, nil, 0)

	sdl.SetRenderDrawColor(renderer, 155, 155, 155, 200)
	render_box(renderer, &C, 3.0)
	render_box(renderer, &L, 3.0)
	render_box(renderer, &R, 3.0)
}
render_triangle_frame :: proc(renderer: ^sdl.Renderer, tri: ^Triangle) {
	C := transform_vertex(ctx.vertices.data[tri.corner])
	L := transform_vertex(ctx.vertices.data[tri.left])
	R := transform_vertex(ctx.vertices.data[tri.right])
	M := mul_vert(add_vert(add_vert(C,L),R), 1.0/3.0)
	if ctx.mode != .None {
		C = add_vert(M,mul_vert(add_vert(C,mul_vert(M,-1)), 0.9))
		L = add_vert(M,mul_vert(add_vert(L,mul_vert(M,-1)), 0.9))
		R = add_vert(M,mul_vert(add_vert(R,mul_vert(M,-1)), 0.9))
	}
	sdl.SetRenderDrawColor(renderer, 15, 255, 15, 255)
	render_line(renderer, ctx, L,C)
	render_line(renderer, ctx, C,R)
	sdl.SetRenderDrawColor(renderer, 255, 255, 255, 255)
	render_line(renderer, ctx, R,L)
	sdl.SetRenderDrawColor(renderer, 155, 155, 155, 200)
	if ctx.mode != .None {
		render_box(renderer, &C, 3.0)
		render_box(renderer, &L, 3.0)
		render_box(renderer, &R, 3.0)
	}
}
render_box :: proc(renderer: ^sdl.Renderer, vert: ^sdl.Vertex, W := f32(8.0)) {
	rect := sdl.FRect {vert.position.x-W, vert.position.y-W,W+1+W,W+1+W}
	sdl.RenderFillRect(renderer, &rect)
}
render_line :: proc(renderer: ^sdl.Renderer, ctx: ^Context, a,b: sdl.Vertex) {
	sdl.RenderLine(renderer, a.position.x, a.position.y, b.position.x, b.position.y)
}

render_triangles :: proc(renderer: ^sdl.Renderer, ctx: ^Context) {
	indices := make([]i32, ctx.triangles.levels[0].slots[0]*3)
	verts := make([]sdl.Vertex, ctx.vertices.levels[0].slots[0])
	defer delete(indices)
	defer delete(verts)
	for I in 0..<ctx.triangles.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.triangles, I))
		tri := ctx.triangles.data[i]
		indices[3*I+0] = i32(slot_to_bin(&ctx.vertices, from_index(int(tri.corner))))
		indices[3*I+1] = i32(slot_to_bin(&ctx.vertices, from_index(int(tri.left))))
		indices[3*I+2] = i32(slot_to_bin(&ctx.vertices, from_index(int(tri.right))))
	}
	for I in 0..<ctx.vertices.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.vertices, I))
		verts[I] = transform_vertex(ctx.vertices.data[i])
	}
	sdl.RenderGeometry(
		renderer, nil,
		raw_data(verts), i32(len(verts)),
		raw_data(indices), i32(len(indices)),
	)
}

render_neighbour :: proc(
	renderer: ^sdl.Renderer,
	ctx: ^Context,
	tri: ^Triangle,
	tri_index: int,
	mode: Mode,
) {

	get_center :: proc(tri: ^Triangle) -> sdl.Vertex {
		C := transform_vertex(ctx.vertices.data[tri.corner])
		L := transform_vertex(ctx.vertices.data[tri.left])
		R := transform_vertex(ctx.vertices.data[tri.right])
		return mul_vert(add_vert(add_vert(C, L), R), 1.0/3.0)
	}

	draw_edge_ray :: proc(
		renderer: ^sdl.Renderer,
		center: sdl.Vertex,
		a, b: sdl.Vertex,
		#any_int index: int,
		long_rays: bool,
	) {

		ab := add_vert(b, mul_vert(a, -1))
		am := add_vert(center, mul_vert(a, -1))

		ab_dot := linalg.dot(ab.position, ab.position)

		t := linalg.dot(am.position, ab.position) / ab_dot
		t = clamp(t, 0, 1)

		E := add_vert(a, mul_vert(ab, t))

		target := E

		if long_rays && index >= 0 {
			target = get_center(&ctx.triangles.data[index])
		}

		D := add_vert(target, mul_vert(center, -1))

		len := linalg.length(D.position)
		if len <= 0 do return

		D.position /= len

		start := add_vert(center, mul_vert(D, 12))

		end := target

		if !long_rays || index < 0 {
			end = add_vert(target, mul_vert(D, -6))
		} else {
			end = add_vert(target, mul_vert(D, -14))
		}

		if index >= 0 {
			sdl.SetRenderDrawColor(renderer, 0, 255, 255, 255)
		} else {
			sdl.SetRenderDrawColor(renderer, 255, 80, 80, 255)
		}

		render_line(renderer, ctx, start, end)

		perp := sdl.Vertex{}
		perp.position.x = -D.position.y
		perp.position.y =  D.position.x

		label_t := f32(0.85)
		if long_rays {
			label_t = 0.30
		}

		text_pos := add_vert(
			start,
			mul_vert(add_vert(end, mul_vert(start, -1)), label_t),
		)

		text_pos = add_vert(
			text_pos,
			mul_vert(perp, 8),
		)

		if text_pos.position.x>-16&&text_pos.position.x<WIDTH+16&&text_pos.position.y>-16&&text_pos.position.y<HEIGHT+16 {
			sdl.RenderDebugTextFormat(
				renderer,
				text_pos.position.x,
				text_pos.position.y,
				"%d",
				index,
			)
		}
	}

	C := transform_vertex(ctx.vertices.data[tri.corner])
	L := transform_vertex(ctx.vertices.data[tri.left])
	R := transform_vertex(ctx.vertices.data[tri.right])
	if linalg.distance(L.position, R.position) < 96.0 do return

	M := mul_vert(add_vert(add_vert(C, L), R), 1.0/3.0)

	if ctx.wireframe && (mode == .Normal || mode == .Longrays){
		draw_edge_ray(renderer, M, L, R, tri.oppositen, mode == .Longrays)
		draw_edge_ray(renderer, M, C, L, tri.leftn, mode == .Longrays)
		draw_edge_ray(renderer, M, C, R, tri.rightn, mode == .Longrays)
	}

	if M.position.x>-16&&M.position.x<WIDTH+16&&M.position.y>-16&&M.position.y<HEIGHT+16 {
		sdl.SetRenderDrawColor(renderer, 255,255,255,255)
//		type: cstring
//
//		switch ctx.operations[tri_index].type {
//			case .MERGE: type = "merge"
//			case .KEEP: type = "keep"
//			case ._SPLIT: type = "split_"
//			case .SPLIT: type = "split"
//			case .INVALID: type = "invalid"
//			case: type = "null"
//		}
		
		sdl.RenderDebugTextFormat(
			renderer,
			M.position.x,
			M.position.y,
			"%d:%d",
//			"%d:%d:%s",
			tri_index,
			int(tri.cbt_depth),
//			type
		)
	}
}
