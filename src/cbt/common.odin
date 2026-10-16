package cbt

import sdl "vendor:sdl3"
import "core:math/noise"
import "core:fmt"

WIDTH, HEIGHT :: HEIGHT/9*16, 600
CBTVertex :: struct {
	position: [3]f32,
	color: sdl.FColor,
}

// Available render drivers
@require_results
get_driver_names :: proc() -> (drivers: []cstring, count: i32) {
	count = sdl.GetNumRenderDrivers()
	drivers = make([]cstring, count)
	for d in 0 ..< count {
		drivers[d] = sdl.GetRenderDriver(d)
	}
	return
}

// Return first driver found in priority list or empty cstring
set_driver_by_priority :: proc(priority_list: []cstring) -> (driver: cstring) {
	driver_list, _ := get_driver_names()
	defer delete(driver_list)
	for priority in priority_list {
		for d in driver_list {
			if d == priority {
				return priority
			}
		}
	}
	return
}

// set driver based on priority per OS type
load_and_set_driver :: proc() -> (driver: cstring) {
	when ODIN_OS == .Linux {
		driver = set_driver_by_priority({"vulkan", "gpu", "opengl", "software"})
	} else when ODIN_OS == .Windows {
		driver = set_driver_by_priority({"vulkan", "direct3d12", "direct3d11", "direct3d", "gpu", "opengl", "software"})
	} else when ODIN_OS == .Darwin { // metal supported on macOS 10.14+ and iOS/tvOS 13.0+
		driver = set_driver_by_priority({"metal", "gpu", "opengl", "software"})
	} else {
		driver = set_driver_by_priority({"gpu", "opengl", "software"})
	}

	if driver == nil {
		fmt.panicf("%s %v", "Unable to load driver from priority list for", ODIN_OS)
	}
	return
}


random_vert_fpoint :: proc(xy: sdl.FPoint, d: u8) -> (vert: CBTVertex) {
	return random_vert_xy(xy.x, xy.y, d)
}
random_vert_xy :: proc(x,y: f32, d: u8) -> (vert: CBTVertex) {
	vert.position = {x, terrain_height(x, y), y}
	vert.color.r = f32(noise.noise_2d(1001+i64(d), {f64(d),f64(d)})*0.5 + 0.5)
	vert.color.g = f32(noise.noise_2d(1010+i64(d), {f64(d),f64(d)})*0.5 + 0.5)
	vert.color.b = f32(noise.noise_2d(1100+i64(d), {f64(d),f64(d)})*0.5 + 0.5)
	vert.color.a = 0.8
	return
}
random_vert :: proc { random_vert_xy, random_vert_fpoint }

terrain_height :: proc(x, z: f32) -> f32 {
	fbm  :f32= 0.0
	freq :f64= 1.0/640.0
	ampl :f32= 2.0
	xz := [2]f64{f64(x), f64(z)}
	for o in i64(0)..<8 {
		fbm += noise.noise_2d(2026+o, xz*freq) * ampl
		freq *= 2.0
		ampl *= 0.5
	}
	return fbm*fbm * 10.0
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
split_vert :: proc(a,b: CBTVertex, d: u8) -> (out: CBTVertex) {
	midpoint := (a.position + b.position) / 2.0
	out = random_vert(midpoint.x, midpoint.z, d)
	return
}
