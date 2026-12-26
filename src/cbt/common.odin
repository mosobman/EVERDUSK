package cbt

import sdl "vendor:sdl3"
import "core:math/noise"
import "core:math/linalg"

SPLIT_EDGE_PIXELS :f32= 4.0
MERGE_EDGE_PIXELS :f32= SPLIT_EDGE_PIXELS/2.0
SPLIT_AREA_PIXELS :f32= SPLIT_EDGE_PIXELS*SPLIT_EDGE_PIXELS
MERGE_AREA_PIXELS :f32= SPLIT_AREA_PIXELS/2.0
RADE :f32= 6_371_000
//RAD :f32= RADE
RAD :f32= 6_371

Vertex :: struct {
	position: [3]f32,
	color: sdl.FColor,
	origin: u8,
}
Vec2 :: [2]f32

random_vert_value :: proc(vert: Vertex, d: u8, origin_index: u8) -> (out: Vertex) {
	out = vert
	random_vert_ptr(&out, d, origin_index)
	return
}
random_vert_ptr :: proc(vert: ^Vertex, d: u8, origin_index: u8) {
	origin := ctx.origins[origin_index]
	vert.origin = origin_index
	vert.position -= origin.position
	vert.position = linalg.normalize(vert.position)
	vert.position = vert.position * origin.radius
	vert.position += origin.position
	vert.color.r = f32(noise.noise_2d(1001+i64(d), {f64(d),f64(d)})*0.5 + 0.5)
	vert.color.g = f32(noise.noise_2d(1010+i64(d), {f64(d),f64(d)})*0.5 + 0.5)
	vert.color.b = f32(noise.noise_2d(1100+i64(d), {f64(d),f64(d)})*0.5 + 0.5)
	vert.color.a = 0.8
	return
}
random_vert :: proc {
	random_vert_ptr, random_vert_value,
}

add_vert :: proc(a,b: sdl.Vertex) -> (out: sdl.Vertex) {
	out.position = a.position + b.position
	out.tex_coord = a.tex_coord + b.tex_coord
	out.color = a.color + b.color
	return
}
mul_vert :: proc(a: sdl.Vertex, t: f32) -> (out: sdl.Vertex) {
	out.position = a.position * t
	out.tex_coord = a.tex_coord * t
	out.color = a.color * t
	return
}
split_vert :: proc(a,b: Vertex) -> (out: Vertex) {
	out.position = (a.position + b.position) / 2.0
	out.color = (a.color + b.color) / 2.0
	out.origin = a.origin
	return
}
