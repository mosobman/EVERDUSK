package height

import ktx "shared:ktx"
import sdl "vendor:sdl3"
import "core:math/linalg"
import "core:fmt"


HEIGHTMAP_WIDTH  :: 7680
HEIGHTMAP_HEIGHT :: 3840

Heightmap_Data :: ^[HEIGHTMAP_HEIGHT][HEIGHTMAP_WIDTH]u16

Heightmap_KTX2 :: struct {
	texture: ^ktx.Texture2,
	data:     Heightmap_Data,
}

SCALE :: 8.0
HEIGHT :: 22000.0 * SCALE
OCEAN :: 12000.0 * SCALE
elevation_f32 :: #force_inline proc "contextless" (s: f32) -> f32 {
	return s * (HEIGHT / 65535.0) - OCEAN
}
elevation_u16 :: #force_inline proc "contextless" (s: u16) -> f32 {
	return elevation_f32(f32(s))
}
elevation :: proc {
	elevation_f32,
	elevation_u16,
}

latlong :: #force_inline proc "contextless" (p: [3]f32) -> (lat,long: f32) {
	p := p
	p = linalg.normalize(p)
	lat  = linalg.asin(clamp(p.y, -1.0, 1.0))
	long = linalg.atan2(p.x,p.z)
	return
}
latlong_to_3d :: #force_inline proc "contextless" (lat, long: f32) -> (p: [3]f32) {
	cos_lat := linalg.cos(lat)
	p.x = linalg.sin(long) * cos_lat
	p.y = linalg.sin(lat)
	p.z = linalg.cos(long) * cos_lat
	return linalg.normalize(p)
}


sample :: proc(t: ^Heightmap_KTX2, d: [3]f32) -> f32 {
	latitude, longitude := latlong(d)
	
	u := longitude / (2.0 * linalg.PI) + 0.5
	v := 0.5 - latitude / linalg.PI
	
	fx := u * f32(HEIGHTMAP_WIDTH) - 0.5
	fy := v * f32(HEIGHTMAP_HEIGHT) - 0.5
	
	x0_raw := i32(linalg.floor(fx))
	y0_raw := i32(linalg.floor(fy))
	
	// Extract the fractional part for linear interpolation weights [0.0, 1.0)
	tx := fx - f32(x0_raw)
	ty := fy - f32(y0_raw)
	tx = tx * tx * (3.0 - 2.0 * tx)
	ty = ty * ty * (3.0 - 2.0 * ty)
	
	x0 := wrap_x(x0_raw)
	y0 := clamp_y(y0_raw)
	x1 := wrap_x(x0_raw + 1)
	y1 := clamp_y(y0_raw + 1)

	// Fetch the four discrete neighboring pixel heights
	c00 := f32(t.data[y0][x0]) // Top-Left
	c10 := f32(t.data[y0][x1]) // Top-Right
	c01 := f32(t.data[y1][x0]) // Bottom-Left
	c11 := f32(t.data[y1][x1]) // Bottom-Right
	
	// Perform proper 2D bilinear interpolation
	top    := linalg.lerp(c00, c10, tx)
	bottom := linalg.lerp(c01, c11, tx)
	res    := linalg.lerp(top, bottom, ty)
	
	return res
}

sample_1 :: proc(t: ^Heightmap_KTX2, d: [3]f32) -> u16 {
	longitude := linalg.atan2(d.x, d.z)
	latitude  := linalg.asin(max(-1.0, min(1.0, d.y)))
	
	u := longitude / (2.0 * linalg.PI) + 0.5
	v := 0.5 - latitude / linalg.PI
	
	fx := u * f32(HEIGHTMAP_WIDTH) - 0.5
	fy := v * f32(HEIGHTMAP_HEIGHT) - 0.5
	
	x0_raw := i32(linalg.floor(fx))
	y0_raw := i32(linalg.floor(fy))
	
	x := wrap_x(x0_raw)
	y := clamp_y(y0_raw)
	
	return t.data[y][x]
}

wrap_x :: proc(x: i32) -> i32 {
	result := x % HEIGHTMAP_WIDTH
	if result < 0 do result += HEIGHTMAP_WIDTH
	return result
}

clamp_y :: proc(y: i32) -> i32 {
	if y < 0 do return 0
	if y >= HEIGHTMAP_HEIGHT do return HEIGHTMAP_HEIGHT - 1
	return y
}

load_heightmap_ktx2 :: proc(path: cstring) -> (heightmap: Heightmap_KTX2, err: ktx.Result) {
	result := ktx.Texture2_CreateFromNamedFile(path, {}, &heightmap.texture)
	if i32(result) != 0 {
		sdl.Log(fmt.ctprintf("Failed to create KTX2: {}, {}", result, path))
		return {}, result
	}

	base := cast(^ktx.Texture)heightmap.texture
	result = ktx.Texture_LoadImageData(base, nil, 0)
	if i32(result) != 0 {
		sdl.Log(fmt.ctprintf("Failed to load KTX2: {}, {}", result, path))
		ktx.Texture_Destroy(base)
		return {}, result
	}

	raw_data := ktx.Texture_GetData(base)
	if raw_data == nil {
	sdl.Log(fmt.ctprintf("Failed to get KTX2: {}, {}", result, path))
		ktx.Texture_Destroy(base)
		return {}, result
	}

	// Verify the image contains exactly one 7680x3840 R16 level.
	expected_size := HEIGHTMAP_WIDTH * HEIGHTMAP_HEIGHT * size_of(u16)
	actual_size := ktx.Texture_GetDataSize(base)
	if uint(actual_size) != uint(expected_size) {
		sdl.Log(fmt.ctprintf("Failed to verify KTX2: {}!={}, {}", actual_size, expected_size, path))
		ktx.Texture_Destroy(base)
		return {}, .FILE_OVERFLOW
	}
	heightmap.data = cast(Heightmap_Data)raw_data

	return
}

destroy_heightmap_ktx2 :: proc(heightmap: ^Heightmap_KTX2) {
	if heightmap.texture != nil {
		ktx.Texture_Destroy(cast(^ktx.Texture)heightmap.texture)
	}

	heightmap.texture = nil
	heightmap.data = nil
}
