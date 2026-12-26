package main

import "core:math/linalg"
import "core:fmt"
import "core:time"
import sdl "vendor:sdl3"
import "core:math/linalg/hlsl"
import cbt "cbt"
import cam "camera"
import hk "height"


// Keep the light source effectively directional across the planet surface.
SUN_ORBIT_RADIUS :: 650_536_000.0
SUN_ORBIT_SPEED :: 0.000008

MeshVertex :: cbt.MeshVertex

GraphicsStruct :: struct {
	triangle:      ^sdl.GPUGraphicsPipeline,
	triangle_wire: ^sdl.GPUGraphicsPipeline,
	effect_pipeline: ^sdl.GPUGraphicsPipeline,
	present_pipeline: ^sdl.GPUGraphicsPipeline,
	scene_color: [2]^sdl.GPUTexture,       // R16G16B16A16_FLOAT
	scene_depth: [2]^sdl.GPUTexture,       // D32_FLOAT
	scene_depth_value: [2]^sdl.GPUTexture, // R32_FLOAT
	scene_sampler: ^sdl.GPUSampler,
	depth_sampler: ^sdl.GPUSampler,
	planets: [256]cbt.MeshPlanet,
	planet_count: u32,
	planet_buffer: ^sdl.GPUBuffer,
	screen_vertices: ^sdl.GPUBuffer,
	vertices:   cbt.UnifiedBuffer(MeshVertex),
	indices:    cbt.UnifiedBuffer(u32),
	indices_count: u32,
	vertices_count: u32,
	mesh_dirty: bool,
	mesh_reported: bool,
	camera_buffer: ^sdl.GPUBuffer,
	camera: cam.Camera,
	sun_direction: hlsl.float3,
	cameraData: CameraData,
	cameraSpeed: hlsl.float,
	target_width, target_height: i32,
}
CameraData :: struct #align(16) {
	ModelMatrix:                  hlsl.float4x4,
	ViewMatrix:                   hlsl.float4x4,
	ProjectionMatrix:             hlsl.float4x4,
	InvModelMatrix:               hlsl.float4x4,
	InvViewMatrix:                hlsl.float4x4,
	InvProjectionMatrix:          hlsl.float4x4,
	ViewProjectionMatrix:         hlsl.float4x4,
	InvViewProjectionMatrix:      hlsl.float4x4,
	ModelViewProjectionMatrix:    hlsl.float4x4,
	InvModelViewProjectionMatrix: hlsl.float4x4,
	CameraPosition:            hlsl.float4,
	LightPosition:             hlsl.float4,
	LightColour:               hlsl.float4,
	CameraForward:             hlsl.float4,
	CameraRight:               hlsl.float4,
	CameraUp:                  hlsl.float4,
	ViewParams:                hlsl.float4,
	PlanetCount:               u32,
	_padding:                  [3]u32,
}

graphics_init :: proc(app: ^AppContext) -> bool {
	gfx := &app.graphics
	gfx.cameraData = {
		LightColour = {2.0, 1.0, 0.5, 1},
	}
	gfx.camera = {
		position = {
			-2827831.500,
			5574610.000,
			1317841.250,
		},
		fov = hlsl.radians(f32(90.0)),
		near = 0.002,
		aspect = 1.0,
		viewport = {f32(WIDTH), f32(HEIGHT)},
		auto_speed = true,
		auto_rot = false,
	}
	gfx.camera.orientation = 0.90403777+0.16006687i-0.3601078j+0.165580019k
	cam.update(&gfx.camera)
	gfx.sun_direction = hlsl.normalize(hlsl.float3{0.8, 0.8, -1.0})
	gfx.cameraSpeed = 14.0

	// The manifest is shared with the Colab builder. Region paths in the JSON
	// are relative to the application asset root; each KTX2 is loaded at startup
	// and decompressed into libktx-owned CPU memory.
	terrain, terrain_ok := hk.load_earth_terrain("earth")
	if !terrain_ok {
		sdl.Log("Failed to load hierarchical terrain from earth/manifest.json")
		return false
	}
	cbt.ctx.terrain = terrain
	// The manifest owns the planet radius. Recreate the initial CBT sphere so
	// its root vertices use the same radius before the worker starts.
	cbt.RAD = terrain.radius_m
	app.cbt_radius = terrain.radius_m
	cbt.init_context()
	sdl.Log(fmt.ctprintf("Loaded {} hierarchical height regions", len(cbt.ctx.terrain.regions)))

	gfx.triangle,_,_=load_graphics_pipeline(app, "triangle",
		{ {0,0}, {0,1}, {0,2} },
		{ {0,.VERTEX} },
		.TRIANGLELIST,
		{ fill_mode=.FILL, cull_mode=.BACK, front_face=.COUNTER_CLOCKWISE },
		{ sample_count=._1 },
		{ compare_op=.GREATER_OR_EQUAL, enable_depth_test=true, enable_depth_write=true },
		{
			{
				.R16G16B16A16_FLOAT,
				{
					src_color_blendfactor   = .SRC_ALPHA,           // Multiply source RGB by source alpha
					dst_color_blendfactor   = .ONE_MINUS_SRC_ALPHA, // Multiply destination RGB by (1 - source alpha)
					color_blend_op          = .ADD,                 // Add the two results together
					
					src_alpha_blendfactor   = .ONE,                 // Keep source alpha fully
					dst_alpha_blendfactor   = .ONE_MINUS_SRC_ALPHA, // Blend with destination alpha
					alpha_blend_op          = .ADD,                 // Add alpha results together
					
					enable_blend            = false,                 // Turn blending ON
				},
			},
			{format=.R32_FLOAT, blend_state={enable_blend=false}},
		},
		app.depth_format,
		true,
	)
	
	gfx.triangle_wire,_,_=load_graphics_pipeline(app, "triangle",
		{ {0,0}, {0,1}, {0,2} },
		{ {0,.VERTEX} },
		.TRIANGLELIST,
		{ fill_mode=.LINE, cull_mode=.NONE, front_face=.COUNTER_CLOCKWISE },
		{ sample_count=._1 },
		{ compare_op=.GREATER_OR_EQUAL, enable_depth_test=true, enable_depth_write=true },
		{
			{
				.R16G16B16A16_FLOAT,
				{
					src_color_blendfactor   = .SRC_ALPHA,           // Multiply source RGB by source alpha
					dst_color_blendfactor   = .ONE_MINUS_SRC_ALPHA, // Multiply destination RGB by (1 - source alpha)
					color_blend_op          = .ADD,                 // Add the two results together
					
					src_alpha_blendfactor   = .ONE,                 // Keep source alpha fully
					dst_alpha_blendfactor   = .ONE_MINUS_SRC_ALPHA, // Blend with destination alpha
					alpha_blend_op          = .ADD,                 // Add alpha results together
					
					enable_blend            = true,                 // Turn blending ON
				},
			},
			{format=.R32_FLOAT, blend_state={enable_blend=false}},
		},
		app.depth_format,
		true,
	)
	fullscreen_raster := sdl.GPURasterizerState{fill_mode=.FILL, cull_mode=.NONE, front_face=.COUNTER_CLOCKWISE}
	fullscreen_depth := sdl.GPUDepthStencilState{compare_op=.ALWAYS, enable_depth_test=true, enable_depth_write=true}
	depth_preserving_targets := []sdl.GPUColorTargetDescription{
		{format=.R16G16B16A16_FLOAT},
		{format=.R32_FLOAT},
	}
	gfx.effect_pipeline,_,_ = load_graphics_pipeline(app, "effect",
		{ {0,0} }, { {0,.VERTEX} }, .TRIANGLELIST,
		fullscreen_raster, {sample_count=._1}, fullscreen_depth,
		depth_preserving_targets, app.depth_format, true)
	gfx.present_pipeline,_,_ = load_graphics_pipeline(app, "present",
		{ {0,0} }, { {0,.VERTEX} }, .TRIANGLELIST,
		fullscreen_raster, {sample_count=._1}, {compare_op=.ALWAYS, enable_depth_test=false, enable_depth_write=false},
		[]sdl.GPUColorTargetDescription{{format=app.swapchain_format}}, .INVALID, false)
	if gfx.triangle == nil || gfx.triangle_wire == nil || gfx.effect_pipeline == nil ||
	   gfx.present_pipeline == nil {
		return false
	}
	screenvertices : [](struct #packed {
		position: hlsl.float2,
	}) = {
		{{-1.0, -1.0}},
		{{-1.0,  3.0}},
		{{ 3.0, -1.0}},
	}
	gfx.screen_vertices = create_gpu_buffer(app.gpu, {.VERTEX}, screenvertices[:])

	ok: bool
	gfx.vertices, ok = cbt.unified_buffer_create_empty(
		app.gpu,
		{.VERTEX},
		MeshVertex,
		len(cbt.ctx.vertices.data),
	)
	if !ok do return false

	gfx.indices, ok = cbt.unified_buffer_create_empty(
		app.gpu,
		{.INDEX},
		u32,
		len(cbt.ctx.triangles.data) * 3,
	)
	if !ok {
		cbt.unified_buffer_destroy(&gfx.vertices)
		return false
	}
/*
	Neighbours :: struct #packed {
		twin:  i32,
		left:  i32,
		right: i32,
		code:  u64,
	}
	gfx.neighbours = create_gpu_buffer(app.gpu, {
		.COMPUTE_STORAGE_READ,
		.COMPUTE_STORAGE_WRITE,
	}, []Neighbours{
		{0,-1,-1, 0},
		{1,-1,-1, 1},
	})
	Allocator :: struct #packed {
		a01: [00001]u32,
		a02: [00002]u32,
		a03: [00004]u32,
		a04: [00008]u32,
		a05: [00016]u32,
		a06: [00032]u32,
		a07: [00064]u32,
		a08: [00128]u32,
		a09: [00256]u32,
		a10: [00512]u32,
		a11: [01024]u32,
		a12: [02048]u32,
		a13: [04096]u32,
		a14: [08192]u32,
		a15: [16384]u32,
		a16: [32768]u32,
		a17: [65536]u32,
	}
	gfx.allocator = create_gpu_buffer(app.gpu, {
		.COMPUTE_STORAGE_READ,
		.COMPUTE_STORAGE_WRITE,
	}, []Allocator{{}})
*/
	gfx.camera_buffer = create_gpu_buffer(app.gpu, {
		.GRAPHICS_STORAGE_READ,
		.COMPUTE_STORAGE_READ,
		.COMPUTE_STORAGE_WRITE,
	}, []CameraData{gfx.cameraData})
	gfx.planet_buffer = create_gpu_buffer(app.gpu, {.GRAPHICS_STORAGE_READ}, gfx.planets[:])
	if gfx.camera_buffer == nil || gfx.planet_buffer == nil do return false
	gfx.scene_sampler = sdl.CreateGPUSampler(app.gpu, {
		min_filter=.LINEAR, mag_filter=.LINEAR, mipmap_mode=.LINEAR,
		address_mode_u=.CLAMP_TO_EDGE, address_mode_v=.CLAMP_TO_EDGE, address_mode_w=.CLAMP_TO_EDGE,
		max_anisotropy=1, max_lod=0,
	})
	if gfx.scene_sampler == nil do return false
	gfx.depth_sampler = sdl.CreateGPUSampler(app.gpu, {
		min_filter=.LINEAR, mag_filter=.LINEAR, mipmap_mode=.LINEAR,
		address_mode_u=.CLAMP_TO_EDGE, address_mode_v=.CLAMP_TO_EDGE, address_mode_w=.CLAMP_TO_EDGE,
		max_anisotropy=1,
	})
	if gfx.depth_sampler == nil do return false
	return graphics_update_scene_targets(app)
}

graphics_update_scene_targets :: proc(app: ^AppContext) -> bool {
	gfx := &app.graphics
	width, height := app.pixel_size.x, app.pixel_size.y
	if !sdl.GPUTextureSupportsFormat(app.gpu, .R16G16B16A16_FLOAT, .D2, {.COLOR_TARGET,.SAMPLER}) {
		sdl.Log("GPU does not support sampled RGBA16F color targets")
		return false
	}
	if !sdl.GPUTextureSupportsFormat(app.gpu, .R32_FLOAT, .D2, {.COLOR_TARGET,.SAMPLER}) {
		sdl.Log("GPU does not support R32_FLOAT sampled color targets for reverse-Z depth")
		return false
	}
	if !sdl.GPUTextureSupportsFormat(app.gpu, .D32_FLOAT, .D2, {.DEPTH_STENCIL_TARGET}) {
		sdl.Log("GPU does not support D32_FLOAT depth targets")
		return false
	}
	if width <= 0 || height <= 0 {
		for i in 0..<2 {
			if gfx.scene_color[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_color[i])
			if gfx.scene_depth[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_depth[i])
			if gfx.scene_depth_value[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_depth_value[i])
			gfx.scene_color[i], gfx.scene_depth[i], gfx.scene_depth_value[i] = nil, nil, nil
		}
		gfx.target_width, gfx.target_height = 0, 0
		return true
	}
	if gfx.target_width == width && gfx.target_height == height &&
	   gfx.scene_color[0] != nil && gfx.scene_color[1] != nil &&
	   gfx.scene_depth[0] != nil && gfx.scene_depth[1] != nil &&
	   gfx.scene_depth_value[0] != nil && gfx.scene_depth_value[1] != nil {
		return true
	}

	new_color: [2]^sdl.GPUTexture
	new_depth: [2]^sdl.GPUTexture
	new_depth_value: [2]^sdl.GPUTexture
	for i in 0..<2 {
		new_color[i] = sdl.CreateGPUTexture(app.gpu, {
			type=.D2, format=.R16G16B16A16_FLOAT, usage={.COLOR_TARGET,.SAMPLER},
			width=u32(width), height=u32(height), layer_count_or_depth=1, num_levels=1, sample_count=._1,
		})
		if new_color[i] == nil do break
		new_depth[i] = sdl.CreateGPUTexture(app.gpu, {
			type=.D2, format=.D32_FLOAT, usage={.DEPTH_STENCIL_TARGET},
			width=u32(width), height=u32(height), layer_count_or_depth=1, num_levels=1, sample_count=._1,
		})
		if new_depth[i] == nil do break
		new_depth_value[i] = sdl.CreateGPUTexture(app.gpu, {
			type=.D2, format=.R32_FLOAT, usage={.COLOR_TARGET,.SAMPLER},
			width=u32(width), height=u32(height), layer_count_or_depth=1, num_levels=1, sample_count=._1,
		})
		if new_depth_value[i] == nil do break
	}
	if new_color[0] == nil || new_color[1] == nil ||
	   new_depth[0] == nil || new_depth[1] == nil ||
	   new_depth_value[0] == nil || new_depth_value[1] == nil {
		for i in 0..<2 {
			if new_color[i] != nil do sdl.ReleaseGPUTexture(app.gpu, new_color[i])
			if new_depth[i] != nil do sdl.ReleaseGPUTexture(app.gpu, new_depth[i])
			if new_depth_value[i] != nil do sdl.ReleaseGPUTexture(app.gpu, new_depth_value[i])
		}
		sdl.Log("Failed to create scene render targets: %s", sdl.GetError())
		return false
	}
	for i in 0..<2 {
		if gfx.scene_color[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_color[i])
		if gfx.scene_depth[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_depth[i])
		if gfx.scene_depth_value[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_depth_value[i])
		gfx.scene_color[i] = new_color[i]
		gfx.scene_depth[i] = new_depth[i]
		gfx.scene_depth_value[i] = new_depth_value[i]
	}
	gfx.target_width, gfx.target_height = width, height
	return true
}

graphics_copy_cbt_mesh :: proc(app: ^AppContext) -> bool {
	gfx := &app.graphics
	ctx := cbt.ctx
	if ctx == nil do return false
	if cbt.worker_has_error(ctx) do return false
	vertex_count, index_count, planet_count, copied := cbt.copy_ready_mesh(ctx, gfx.vertices.data, gfx.indices.data, gfx.planets[:])
	if !copied do return true
	if vertex_count == 0 || index_count == 0 || index_count%3 != 0 {
		sdl.Log("CBT produced an empty or invalid render mesh: %d vertices, %d indices", int(vertex_count), int(index_count))
		return false
	}
	gfx.vertices_count = vertex_count
	gfx.indices_count = index_count / 3
	gfx.planet_count = planet_count
	gfx.cameraData.PlanetCount = planet_count
	upload_gpu_buffer(app.gpu, gfx.planet_buffer, gfx.planets[:])
	upload_gpu_buffer(app.gpu, gfx.camera_buffer, []CameraData{gfx.cameraData})
	gfx.mesh_dirty = true
	if !gfx.mesh_reported {
		tan_half_fov_y := linalg.sin(gfx.camera.fov*0.5) / linalg.cos(gfx.camera.fov*0.5)
		tan_half_fov_x := tan_half_fov_y * gfx.camera.aspect
		visible_vertices := 0
		for vertex in gfx.vertices.data[:vertex_count] {
			position := cam.world_to_camera(&gfx.camera, {
				vertex.position.x,
				vertex.position.y,
				vertex.position.z,
			})
			if position.z >= gfx.camera.near &&
			   abs(position.x) <= position.z*tan_half_fov_x &&
			   abs(position.y) <= position.z*tan_half_fov_y {
				visible_vertices += 1
			}
		}
		sdl.Log(
			"CBT render mesh ready: %d vertices, %d triangles, %d vertices in camera frustum",
			int(vertex_count),
			int(gfx.indices_count),
			visible_vertices,
		)
		gfx.mesh_reported = true
	}
	return true
}

/*
calc_color :: proc(pos, nor: hlsl.float3) -> (col: hlsl.float4) {
	col.a = 1.0
	posnor := hlsl.normalize(pos)
	steep := clamp(hlsl.dot_float3(nor, posnor), 0.0, 1.0)
	steep = hlsl.pow(steep, 5.0)
	mn :: 50.0
	v := nose.noise_3d_fallback(2026, ([3]f64)(pos.xyz))
	alttd := hlsl.length(pos)-(cbt.RAD)
	snowy := clamp(hlsl.smoothstep(mn, mn+abs(v)+1.0, alttd), 0.0, 1.0)
	water := clamp(hlsl.smoothstep(5.0, -5.0, alttd), 0.0, 1.0)
	poles := hlsl.pow(clamp(abs(hlsl.dot_float3(posnor, {0,1,0})), 0.0, 1.0), 5.0)
	col.rgb = hlsl.lerp_float3({0.337, 0.490, 0.275}, {0.588, 0.294, 0.000}, 1.0-steep)
	col.rgb = hlsl.lerp_float3(col.rgb, {1,1,1}, clamp(snowy+poles, 0.0, 1.0))
	col.rgb = hlsl.lerp_float3(col.rgb, {0.1,0.3,1}, water)

	return
}
*/
graphics_update_cbt_camera :: proc(app: ^AppContext) {
	gfx := &app.graphics
	cbt.update_worker_camera(cbt.ctx, gfx.camera)
}

graphics_update_sun :: proc(app: ^AppContext) {
	elapsed := f32(time.duration_seconds(time.tick_since(app.start)))
	yaw := elapsed * SUN_ORBIT_SPEED
	cos_yaw, sin_yaw := linalg.cos(yaw), linalg.sin(yaw)
	reference := app.graphics.sun_direction
	direction := hlsl.normalize(hlsl.float3{
		reference.x*cos_yaw + reference.z*sin_yaw,
		reference.y,
		-reference.x*sin_yaw + reference.z*cos_yaw,
	})
	position := hlsl.float3{0, 0, 0} + direction * SUN_ORBIT_RADIUS
	app.graphics.cameraData.LightPosition = {position.x, position.y, position.z, 1.0}
}

graphics_render :: proc(
	app: ^AppContext,
	cmdbuf: ^sdl.GPUCommandBuffer,
	swapchain_target: ^sdl.GPUColorTargetInfo,
) -> bool {
	gfx := &app.graphics
	if gfx.target_width <= 0 || gfx.target_height <= 0 do return true
	if gfx.mesh_dirty {
		copy_pass := sdl.BeginGPUCopyPass(cmdbuf)
		if copy_pass == nil do return false
		vertices_uploaded := cbt.unified_buffer_upload(&gfx.vertices, copy_pass)
		indices_uploaded := cbt.unified_buffer_upload(&gfx.indices, copy_pass)
		sdl.EndGPUCopyPass(copy_pass)
		if !vertices_uploaded || !indices_uploaded do return false
		gfx.mesh_dirty = false
	}

	scene_targets := [2]sdl.GPUColorTargetInfo{
		{
			texture = gfx.scene_color[0],
			clear_color = {0.0, 0.0, 0.0, 1.0},
			load_op = .CLEAR,
			store_op = .STORE,
		},
		{
			texture = gfx.scene_depth_value[0],
			clear_color = {0, 0, 0, 0},
			load_op = .CLEAR,
			store_op = .STORE,
		},
	}
	scene_depth := sdl.GPUDepthStencilTargetInfo{
		texture = gfx.scene_depth[0],
		clear_depth = 0.0,
		load_op = .CLEAR,
		store_op = .STORE,
		stencil_load_op = .DONT_CARE,
		stencil_store_op = .DONT_CARE,
	}
	render_pass := sdl.BeginGPURenderPass(cmdbuf, raw_data(scene_targets[:]), u32(len(scene_targets)), &scene_depth)
	if render_pass == nil do return false

	Uniforms :: struct { flatshading: u32 }
	uniforms := Uniforms{app.flatshading?1:0}
	sdl.PushGPUFragmentUniformData(cmdbuf, 0, &uniforms, size_of(Uniforms))
	if !app.wireframe {
		sdl.BindGPUGraphicsPipeline(render_pass, gfx.triangle)
	} else {
		sdl.BindGPUGraphicsPipeline(render_pass, gfx.triangle_wire)
	}
	sdl.SetGPUViewport(render_pass, {0,0,f32(app.pixel_size.x),f32(app.pixel_size.y),0,1})
	buffers := []sdl.GPUBufferBinding{{buffer=gfx.vertices.gpuBuffer, offset=0}}
	indices := sdl.GPUBufferBinding{buffer=gfx.indices.gpuBuffer, offset=0}
	ssbos := []^sdl.GPUBuffer{gfx.camera_buffer}
	sdl.BindGPUVertexStorageBuffers(render_pass, 0, raw_data(ssbos), u32(len(ssbos)))
	sdl.BindGPUFragmentStorageBuffers(render_pass, 0, raw_data(ssbos), u32(len(ssbos)))
	sdl.BindGPUVertexBuffers(render_pass, 0, raw_data(buffers), u32(len(buffers)))
	sdl.BindGPUIndexBuffer(render_pass, indices, ._32BIT)
	sdl.DrawGPUIndexedPrimitives(render_pass, 3*gfx.indices_count, 1, 0, 0, 0)
	sdl.EndGPURenderPass(render_pass)

	if !graphics_run_effect(
		app, cmdbuf, gfx.effect_pipeline,
		gfx.scene_color[0], gfx.scene_depth_value[0],
		gfx.scene_color[1], gfx.scene_depth_value[1], gfx.scene_depth[1],
	) { return false }
	color_index := u32(1)

	present_pass := sdl.BeginGPURenderPass(cmdbuf, swapchain_target, 1, nil)
	if present_pass == nil do return false
	sdl.BindGPUGraphicsPipeline(present_pass, gfx.present_pipeline)
	sdl.SetGPUViewport(present_pass, {0,0,f32(app.pixel_size.x),f32(app.pixel_size.y),0,1})
	present_binding := sdl.GPUTextureSamplerBinding{gfx.scene_color[color_index], gfx.scene_sampler}
	sdl.BindGPUFragmentSamplers(present_pass, 0, &present_binding, 1)
	sdl.DrawGPUPrimitives(present_pass, 3, 1, 0, 0)
	sdl.EndGPURenderPass(present_pass)
	return true
}

graphics_run_effect :: proc(
	app: ^AppContext,
	cmdbuf: ^sdl.GPUCommandBuffer,
	pipeline: ^sdl.GPUGraphicsPipeline,
	input_color, input_depth_value, output_color, output_depth_value, output_depth: ^sdl.GPUTexture,
) -> bool {
	gfx := &app.graphics
	color_targets := [2]sdl.GPUColorTargetInfo{
		{texture=output_color, load_op=.DONT_CARE, store_op=.STORE},
		{texture=output_depth_value, load_op=.DONT_CARE, store_op=.STORE},
	}
	depth_target := sdl.GPUDepthStencilTargetInfo{
		texture=output_depth, clear_depth=0.0, load_op=.CLEAR, store_op=.STORE,
		stencil_load_op=.DONT_CARE, stencil_store_op=.DONT_CARE,
	}
	pass := sdl.BeginGPURenderPass(cmdbuf, raw_data(color_targets[:]), u32(len(color_targets)), &depth_target)
	if pass == nil do return false
	sdl.BindGPUGraphicsPipeline(pass, pipeline)
	sdl.SetGPUViewport(pass, {0,0,f32(gfx.target_width),f32(gfx.target_height),0,1})
	samplers := [2]sdl.GPUTextureSamplerBinding{
		{input_color, gfx.scene_sampler},
		{input_depth_value, gfx.depth_sampler},
	}
	sdl.BindGPUFragmentSamplers(pass, 0, raw_data(samplers[:]), u32(len(samplers)))
	ssbos := [2]^sdl.GPUBuffer{gfx.camera_buffer, gfx.planet_buffer}
	sdl.BindGPUFragmentStorageBuffers(pass, 0, raw_data(ssbos[:]), u32(len(ssbos)))
	buffers := []sdl.GPUBufferBinding{{buffer=gfx.screen_vertices, offset=0}}
	sdl.BindGPUVertexBuffers(pass, 0, raw_data(buffers), u32(len(buffers)))
	sdl.DrawGPUPrimitives(pass, 3, 1, 0, 0)
	sdl.EndGPURenderPass(pass)
	return true
}

graphics_quit :: proc(app: ^AppContext) {
	gfx := &app.graphics
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, gfx.triangle)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, gfx.triangle_wire)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, gfx.effect_pipeline)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, gfx.present_pipeline)
	for i in 0..<2 {
		if gfx.scene_color[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_color[i])
		if gfx.scene_depth[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_depth[i])
		if gfx.scene_depth_value[i] != nil do sdl.ReleaseGPUTexture(app.gpu, gfx.scene_depth_value[i])
	}
	if gfx.scene_sampler != nil do sdl.ReleaseGPUSampler(app.gpu, gfx.scene_sampler)
	if gfx.depth_sampler != nil do sdl.ReleaseGPUSampler(app.gpu, gfx.depth_sampler)
	cbt.unified_buffer_destroy(&gfx.vertices)
	cbt.unified_buffer_destroy(&gfx.indices)
	sdl.ReleaseGPUBuffer(app.gpu, gfx.screen_vertices)
	sdl.ReleaseGPUBuffer(app.gpu, gfx.camera_buffer)
	sdl.ReleaseGPUBuffer(app.gpu, gfx.planet_buffer)
	sdl.ReleaseGPUTransferBuffer(app.gpu, transfer.gpu)
}


graphics_update_camera :: proc(app: ^AppContext, aspect: f32) {
	gfx := &app.graphics
	if app.pixel_size.x > 0 && app.pixel_size.y > 0 {
		gfx.camera.aspect = aspect
		gfx.camera.viewport = {f32(app.pixel_size.x), f32(app.pixel_size.y)}
	}
	cam.update(&gfx.camera)
	model_mat := hlsl.float4x4(1.0)
	inv_model_mat := linalg.inverse(model_mat)

	gfx.cameraData.ModelMatrix = model_mat
	gfx.cameraData.ViewMatrix = gfx.camera.view
	gfx.cameraData.ProjectionMatrix = gfx.camera.projection
	gfx.cameraData.InvModelMatrix = inv_model_mat
	gfx.cameraData.InvViewMatrix = gfx.camera.inverse_view
	gfx.cameraData.InvProjectionMatrix = gfx.camera.inverse_projection
	gfx.cameraData.ViewProjectionMatrix = gfx.camera.view_projection
	gfx.cameraData.InvViewProjectionMatrix = gfx.camera.inverse_view_projection
	gfx.cameraData.ModelViewProjectionMatrix = gfx.camera.view_projection * model_mat
	gfx.cameraData.InvModelViewProjectionMatrix = inv_model_mat * gfx.camera.inverse_view_projection
	right, up, forward := cam.camera_basis(&gfx.camera)
	gfx.cameraData.CameraForward.xyz = forward
	gfx.cameraData.CameraRight.xyz = right
	gfx.cameraData.CameraUp.xyz = up
	gfx.cameraData.ViewParams = {
		linalg.sin(gfx.camera.fov * 0.5) / linalg.cos(gfx.camera.fov * 0.5),
		gfx.camera.aspect,
		gfx.camera.near,
		0.0, // Infinite far plane.
	}
	gfx.cameraData.CameraPosition = {
		gfx.camera.position.x,
		gfx.camera.position.y,
		gfx.camera.position.z,
		1.0,
	}
	gfx.cameraData.PlanetCount = gfx.planet_count
	upload_gpu_buffer(app.gpu, gfx.camera_buffer, []CameraData{gfx.cameraData})
}
