package main

//import fn "shared:fast_noise"
import fn2 "./fn2"
import "core:math/linalg/hlsl"


noise: struct {
	noise: []f32,
	width,height: int,
	//scale: f32,
}

init_noise :: proc(seed: int=1, width,height: int, scale, step: f32) {
	//noise.scale = scale
	noise.width = width
	noise.height = height
	simplex := fn2.new_super_simplex()
	simplex->set_feature_scale(scale)->set_seed_offset(0)->set_output_min(-0.9)->set_output_max(0.9)
	fractal := fn2.new_fractal_fbm()
	fractal->set_source(simplex)->set_gain(0.5)->set_weighted_strength(0.0)->set_octaves(12)->set_lacunarity(2.0)
	multiply := fn2.new_multiply()
	multiply->set_lhs3(fractal)->set_rhs2(fractal)
	noise.noise = make([]f32, (noise.width+1)*(noise.height+1))
	multiply->gen_grid_2d(noise.noise, (noise.width+1), (noise.height+1), step, seed)
	return
}
	
uninit_noise :: proc() {
	// Unimplemented
	delete(noise.noise)
}

apply_noise :: proc(pos: ^hlsl.float3, i,j: int) {
	pos.y = noise.noise[i + j*(noise.width+1)]*42.0
}
