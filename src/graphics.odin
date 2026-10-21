package main

import "core:math/linalg"
import "core:time"
import nose "core:math/noise"
import sdl "vendor:sdl3"
import "core:math/linalg/hlsl"
import cbt "cbt"
import cam "camera"


SUN_ORBIT_RADIUS :: 65_536.0
SUN_BASE_HEIGHT :: 25_000.0
SUN_HEIGHT_AMPLITUDE :: 15_000.0
SUN_ORBIT_SPEED :: 0.2
SUN_HEIGHT_FREQUENCY :: 0.5

MeshVertex :: struct #packed {
	position: hlsl.float3,
	normal:   hlsl.float3,
	colour:   hlsl.float4,
}

GraphicsStruct :: struct {
	prepare_dispatch: ^sdl.GPUComputePipeline,
	update_stable:    ^sdl.GPUComputePipeline,
	blinn_phong:      ^sdl.GPUGraphicsPipeline,
	blinn_phong_wire: ^sdl.GPUGraphicsPipeline,
	vertices:   cbt.UnifiedBuffer(MeshVertex),
	indices:    cbt.UnifiedBuffer(u32),
	indices_count: u32,
	vertices_count: u32,
	mesh_dirty: bool,
//	neighbours: ^sdl.GPUBuffer,
//	indirects:  ^sdl.GPUBuffer,
//	allocator:  ^sdl.GPUBuffer,
	camera_buffer: ^sdl.GPUBuffer,
	camera: cam.Camera,
	cameraData: CameraData,
	cameraSpeed: hlsl.float,
}
CameraData :: struct #align(16) {
	ModelMatrix:               hlsl.float4x4,
	ViewMatrix:                hlsl.float4x4,
	ProjectionMatrix:          hlsl.float4x4,
	ViewProjectionMatrix:      hlsl.float4x4,
	ModelViewProjectionMatrix: hlsl.float4x4,
	CameraPosition:            hlsl.float4,
	LightPosition:             hlsl.float4,
	LightColour:               hlsl.float4,
}

graphics_init :: proc(app: ^AppContext) -> bool {
	gfx := &app.graphics
	gfx.cameraData = { 1.0, 1.0, 1.0, 1.0, 1.0,
		{   0,   0,  0,  1},
		{5000,5000,5000, 1},
		{0.4, 0.4, 0.4, 1},
	}
	gfx.camera = {
		position = {0, cbt.RAD*1.1, -cbt.RAD},
		fov = hlsl.radians(f32(90.0)),
		near = 0.002,
		far = 100000.0,
		aspect = 1.0,
		viewport = {f32(WIDTH), f32(HEIGHT)},
	}
	cam.set_yaw_pitch_roll(&gfx.camera, hlsl.radians(f32(180.0)), 0, 0)
	gfx.cameraSpeed = 4.6
	gfx.blinn_phong,_,_=load_graphics_pipeline(app, "triangle",
		{ {0,0}, {0,1}, {0,2} },
		{ {0,.VERTEX} },
		.TRIANGLELIST,
		{ fill_mode=.FILL, cull_mode=.BACK, front_face=.COUNTER_CLOCKWISE },
		{ sample_count=._1 },
		{ compare_op=.LESS, enable_depth_test =true, enable_depth_write=true },
		{
			{
				app.swapchain_format,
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
		},
		app.depth_format,
		true,
	)
	
	gfx.blinn_phong_wire,_,_=load_graphics_pipeline(app, "triangle",
		{ {0,0}, {0,1}, {0,2} },
		{ {0,.VERTEX} },
		.TRIANGLELIST,
		{ fill_mode=.LINE, cull_mode=.NONE, front_face=.COUNTER_CLOCKWISE },
		{ sample_count=._1 },
		{ compare_op=.LESS, enable_depth_test =true, enable_depth_write=true },
		{
			{
				app.swapchain_format,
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
		},
		app.depth_format,
		true,
	)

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
	return true
}

graphics_update_cbt_mesh :: proc(app: ^AppContext) -> bool {
	gfx := &app.graphics
	ctx := cbt.ctx
	if ctx == nil do return false

	vertex_count := ctx.vertices.levels[0].slots[0]
	triangle_count := ctx.triangles.levels[0].slots[0]
	if vertex_count > u32(len(gfx.vertices.data)) do return false
	if triangle_count > u32(len(gfx.indices.data) / 3) do return false

	mesh_changed := gfx.vertices_count != vertex_count || gfx.indices_count != triangle_count
	vertex_map := make([]u32, len(ctx.vertices.data), allocator=context.temp_allocator)
	for &index in vertex_map {
		index = 0xFFFF_FFFF
	}

	for I in 0..<vertex_count {
		source_index := cbt.to_index(cbt.bin_to_slot(&ctx.vertices, I))
		source := ctx.vertices.data[source_index]
		vertex_map[source_index] = I

		vertex: MeshVertex = {
			position = {
				 source.position.x,
				 source.position.y,
				-source.position.z,
			},
			normal = {0,1,0},
			colour = {source.color.r, source.color.g, source.color.b, source.color.a},
		}
		old_vertex := gfx.vertices.data[I]
		if old_vertex.position.x != vertex.position.x ||
		   old_vertex.position.y != vertex.position.y ||
		   old_vertex.position.z != vertex.position.z ||
		   old_vertex.colour.x != vertex.colour.x ||
		   old_vertex.colour.y != vertex.colour.y ||
		   old_vertex.colour.z != vertex.colour.z ||
		   old_vertex.colour.w != vertex.colour.w {
			mesh_changed = true
		}
		gfx.vertices.data[I] = vertex
	}

	for I in 0..<triangle_count {
		source_index := cbt.to_index(cbt.bin_to_slot(&ctx.triangles, I))
		tri := ctx.triangles.data[source_index]
		if tri.corner >= u32(len(vertex_map)) || tri.left >= u32(len(vertex_map)) || tri.right >= u32(len(vertex_map)) {
			return false
		}

		corner := vertex_map[tri.corner]
		left := vertex_map[tri.left]
		right := vertex_map[tri.right]
		if corner == 0xFFFF_FFFF || left == 0xFFFF_FFFF || right == 0xFFFF_FFFF {
			return false
		}

		if gfx.indices.data[3*I+0] != corner ||
		   gfx.indices.data[3*I+1] != left ||
		   gfx.indices.data[3*I+2] != right {
			mesh_changed = true
		}
		gfx.indices.data[3*I+0] = corner
		gfx.indices.data[3*I+1] = left
		gfx.indices.data[3*I+2] = right
	}

	normals := make([]hlsl.float3, vertex_count, allocator=context.temp_allocator)
	vertex_origins := make([]u8, vertex_count, allocator=context.temp_allocator)
	vertex_origin_set := make([]bool, vertex_count, allocator=context.temp_allocator)
	for I in 0..<triangle_count {
		tri_index := cbt.to_index(cbt.bin_to_slot(&ctx.triangles, I))
		tri := ctx.triangles.data[tri_index]
		corner := gfx.indices.data[3*I+0]
		left := gfx.indices.data[3*I+1]
		right := gfx.indices.data[3*I+2]
		origin_index := cbt.cbt_origin(tri.cbt_data)
		for vertex_slot in 0..<3 {
			vertex_index := gfx.indices.data[3*I+u32(vertex_slot)]
			if vertex_origin_set[vertex_index] && vertex_origins[vertex_index] != origin_index {
				return false
			}
			vertex_origins[vertex_index] = origin_index
			vertex_origin_set[vertex_index] = true
		}
		p0 := gfx.vertices.data[corner].position
		p1 := gfx.vertices.data[left].position
		p2 := gfx.vertices.data[right].position
		face_normal := hlsl.cross(p1-p0, p2-p0)
		//if face_normal.y < 0 do face_normal = -face_normal
		normals[corner] += face_normal
		normals[left] += face_normal
		normals[right] += face_normal
	}
	for I in 0..<vertex_count {
		normal := normals[I]
		pos := gfx.vertices.data[I].position
		origin := ctx.origins[vertex_origins[I]]
		if hlsl.dot_float3(normal, normal) > 0 do normal = hlsl.normalize(normal)
		else do normal = hlsl.normalize(pos - origin.position)
		old_normal := gfx.vertices.data[I].normal
		if old_normal.x != normal.x || old_normal.y != normal.y || old_normal.z != normal.z {
			mesh_changed = true
		}
		gfx.vertices.data[I].normal = normal
		render_origin := origin
		render_origin.position *= {1,1,-1}
		gfx.vertices.data[I].colour = calc_color(pos, normal, render_origin)
	}

	gfx.vertices_count = vertex_count
	gfx.indices_count = triangle_count
	gfx.mesh_dirty = mesh_changed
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
calc_color :: proc(pos, nor: [3]f32, origin: cbt.Origin) -> (col: hlsl.float4) {
	col.a = 1.0
	relative_pos := pos - origin.position
	posnor := hlsl.normalize(relative_pos)
	steep := clamp(hlsl.dot_float3(nor, posnor), 0.0, 1.0)
	steep = hlsl.pow(steep, 5.0)
	mn :: 45.0
	v := nose.noise_3d_fallback(2026, ([3]f64)(relative_pos.xyz))*0.5 + 0.5
	alttd := hlsl.length(relative_pos)-origin.radius
	snowy := clamp(hlsl.smoothstep(mn, mn+v+1.0, alttd), 0.0, 1.0)
	water := clamp(hlsl.smoothstep(5.0, -5.0, alttd), 0.0, 1.0)

	lat := abs(hlsl.dot_float3(posnor, {0,1,0}))
	
	poles := hlsl.smoothstep(0.85-v/25.0, 0.95+v/25.0, lat)

	col.rgb = hlsl.lerp_float3({0.337, 0.490, 0.275}, {0.588, 0.294, 0.000}, 1.0-steep)
	col.rgb = hlsl.lerp_float3(col.rgb, {1,1,1}, clamp(snowy+poles, 0.0, 1.0))
	col.rgb = hlsl.lerp_float3(col.rgb, {0.1,0.3,1}, water)

	return
}


graphics_update_cbt_camera :: proc(app: ^AppContext) {
	gfx := &app.graphics
	cbt.set_camera(cbt.ctx, &gfx.camera)
}

graphics_update_sun :: proc(app: ^AppContext) {
	elapsed := f32(time.duration_seconds(time.tick_since(app.start)))
	yaw := elapsed * SUN_ORBIT_SPEED
	pitch := linalg.sin(elapsed * SUN_HEIGHT_FREQUENCY)
	app.graphics.cameraData.LightPosition = {
		SUN_ORBIT_RADIUS * linalg.cos(yaw),
		SUN_BASE_HEIGHT + SUN_HEIGHT_AMPLITUDE * pitch,
		SUN_ORBIT_RADIUS * linalg.sin(yaw),
		1.0,
	}
}

graphics_render :: proc(app: ^AppContext, cmdbuf: ^sdl.GPUCommandBuffer, colorTargetInfo: ^sdl.GPUColorTargetInfo, depthTargetInfo: ^sdl.GPUDepthStencilTargetInfo) -> bool {
	gfx := &app.graphics
	if gfx.mesh_dirty {
		copy_pass := sdl.BeginGPUCopyPass(cmdbuf)
		if copy_pass == nil do return false
		vertices_uploaded := cbt.unified_buffer_upload(&gfx.vertices, copy_pass)
		indices_uploaded := cbt.unified_buffer_upload(&gfx.indices, copy_pass)
		sdl.EndGPUCopyPass(copy_pass)
		if !vertices_uploaded || !indices_uploaded do return false
		gfx.mesh_dirty = false
	}

	render_pass := sdl.BeginGPURenderPass(cmdbuf, colorTargetInfo, 1, depthTargetInfo)
	if render_pass == nil do return false
	
	Uniforms :: struct {
		flatshading: u32,
	}
	uniforms := Uniforms {
		app.flatshading?1:0,
	}
	sdl.PushGPUFragmentUniformData(cmdbuf, 0, &uniforms, size_of(Uniforms))
	if !app.wireframe {
		sdl.BindGPUGraphicsPipeline(render_pass, gfx.blinn_phong)
	} else {
		sdl.BindGPUGraphicsPipeline(render_pass, gfx.blinn_phong_wire)
	}
	sdl.SetGPUViewport(render_pass, {0,0,f32(app.pixel_size.x),f32(app.pixel_size.y),0,1})
	buffers := []sdl.GPUBufferBinding {
		{ buffer=gfx.vertices.gpuBuffer, offset=0 },
	}
	indices := sdl.GPUBufferBinding {
		buffer=gfx.indices.gpuBuffer, offset=0,
	}
	ssbos := []^sdl.GPUBuffer {
		gfx.camera_buffer,
	}
	sdl.BindGPUVertexStorageBuffers(render_pass, 0, raw_data(ssbos), u32(len(ssbos)))
	sdl.BindGPUFragmentStorageBuffers(render_pass, 0, raw_data(ssbos), u32(len(ssbos)))
	sdl.BindGPUVertexBuffers(render_pass, 0, raw_data(buffers), u32(len(buffers)))
	sdl.BindGPUIndexBuffer(render_pass, indices, ._32BIT)
	sdl.DrawGPUIndexedPrimitives(render_pass, 3*gfx.indices_count, 1, 0, 0, 0)

	sdl.EndGPURenderPass(render_pass)
	return true
}


graphics_quit :: proc(app: ^AppContext) {
	gfx := &app.graphics
	sdl.ReleaseGPUComputePipeline(app.gpu, gfx.prepare_dispatch)
	sdl.ReleaseGPUComputePipeline(app.gpu, gfx.update_stable)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, gfx.blinn_phong)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, gfx.blinn_phong_wire)
	cbt.unified_buffer_destroy(&gfx.vertices)
	cbt.unified_buffer_destroy(&gfx.indices)
//	sdl.ReleaseGPUBuffer(app.gpu, gfx.neighbours)
//	sdl.ReleaseGPUBuffer(app.gpu, gfx.indirects)
	sdl.ReleaseGPUBuffer(app.gpu, gfx.camera_buffer)
	sdl.ReleaseGPUTransferBuffer(app.gpu, transfer.gpu)
}


graphics_update_camera :: proc(app: ^AppContext, aspect: f32) {
	gfx := &app.graphics
	gfx.camera.aspect = aspect
	cam.update(&gfx.camera)
	model_mat := hlsl.float4x4(1.0) 

	mvp := gfx.camera.view_projection * model_mat

	gfx.cameraData.ModelMatrix               = model_mat
	gfx.cameraData.ViewMatrix                = gfx.camera.view
	gfx.cameraData.ProjectionMatrix          = gfx.camera.projection
	gfx.cameraData.ViewProjectionMatrix      = gfx.camera.view_projection
	gfx.cameraData.ModelViewProjectionMatrix = mvp
	gfx.cameraData.CameraPosition = {
		gfx.camera.position.x,
		gfx.camera.position.y,
		gfx.camera.position.z,
		1.0,
	}
	
	upload_gpu_buffer(app.gpu, gfx.camera_buffer, []CameraData{gfx.cameraData})
}
