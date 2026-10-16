package main

import "core:math/linalg"
import sdl "vendor:sdl3"
import "core:math/linalg/hlsl"


GraphicsStruct :: struct {
	prepare_dispatch: ^sdl.GPUComputePipeline,
	update_stable:    ^sdl.GPUComputePipeline,
	blinn_phong:      ^sdl.GPUGraphicsPipeline,
	blinn_phong_wire: ^sdl.GPUGraphicsPipeline,
	vertices:   ^sdl.GPUBuffer,
	indices:    ^sdl.GPUBuffer,
	indices_count: u32,
	neighbours: ^sdl.GPUBuffer,
//	indirects:  ^sdl.GPUBuffer,
//	allocator:  ^sdl.GPUBuffer,
	camera:     ^sdl.GPUBuffer,
	cameraData: CameraData,
	cameraPitch, cameraYaw, cameraFovy, cameraNear, cameraFar, cameraSpeed: hlsl.float,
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

graphics_init :: proc(app: ^AppContext) {
	gfx := &app.graphics
	gfx.cameraData = { 1.0, 1.0, 1.0, 1.0, 1.0,
		{   0,   30.0,  -5,  1},
		{5000,5000,5000, 1},
		{0.4, 0.4, 0.4, 1},
	}
	gfx.cameraFovy = 90.0
	gfx.cameraNear = 0.1
	gfx.cameraFar = 10000.0
	gfx.cameraYaw = 180.0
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
					
					enable_blend            = true,                 // Turn blending ON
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
	Vertex :: struct #packed {
		position: hlsl.float3,
		normal:   hlsl.float3,
		colour:   hlsl.float4,
	}
	S :: 4096
	C :: 4096
	step := (f32(S) / f32(C)) * 1.0
	init_noise(1, C+1, C+1, 512.0, step)
	defer uninit_noise()
	vertices := make([dynamic]Vertex)
	defer delete(vertices)
	for y in 0..<C+1 {
		for x in 0..<C+1 {
			vertex: Vertex
//			vertex.colour.r = f32(x)/f32(WC)
//			vertex.colour.g = f32(y)/f32(HC)
//			vertex.colour.b = (vertex.colour.r+vertex.colour.g) / hlsl.SQRT_TWO
			vertex.colour.a = 1
			vertex.position.x = f32(x)/f32(C) - 0.5
			vertex.position.z = f32(y)/f32(C) - 0.5
			A := vertex.position + {f32(1.0)/f32(C),0,0} - {0.5,0,0.5}
			B := vertex.position + {0,0,f32(1.0)/f32(C)} - {0.5,0,0.5}
			apply_noise(&vertex.position, x,y)
			apply_noise(&A, x+1,y)
			apply_noise(&B, x,y+1)
			vertex.position.xz *= S; A.xz *= S; B.xz *= S
			vertex.normal = -hlsl.normalize(hlsl.cross(B-vertex.position, A-vertex.position))
			t := clamp(hlsl.dot_float3(vertex.normal, {0,1,0}), 0.0, 1.0)
			vertex.colour.rgb = hlsl.lerp_float3({0.5,0.2,0.1}, {0.4,0.9,0.6}, hlsl.pow(t, 64.0))
			if vertex.position.y > 41.0 {
				vertex.colour.rgb = {1,1,1}
			}
			append(&vertices, vertex)
		}
	}
	gfx.vertices = create_gpu_buffer(app.gpu, {
		.VERTEX,
		.COMPUTE_STORAGE_READ,
		.COMPUTE_STORAGE_WRITE,
	}, vertices[:])
	Indices :: struct #packed {
		corner: u32,
		left:   u32,
		right:  u32,
	}
	
	indices := make([dynamic]Indices)
	defer delete(indices)
	for y in u32(0)..<C {
		for x in u32(0)..<C {
			append(&indices, Indices{
				corner = x   + (y  )*(C+1),
				left   = x   + (y+1)*(C+1),
				right  = x+1 + (y  )*(C+1),
			})
			append(&indices, Indices{
				corner = x+1 + (y+1)*(C+1),
				left   = x+1 + (y  )*(C+1),
				right  = x   + (y+1)*(C+1),
			})
		}
	}
	gfx.indices_count = u32(len(indices))
	gfx.indices = create_gpu_buffer(app.gpu, {
		.INDEX,
		.COMPUTE_STORAGE_READ,
		.COMPUTE_STORAGE_WRITE,
	}, indices[:])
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
	gfx.camera = create_gpu_buffer(app.gpu, {
		.GRAPHICS_STORAGE_READ,
		.COMPUTE_STORAGE_READ,
		.COMPUTE_STORAGE_WRITE,
	}, []CameraData{gfx.cameraData})
}

graphics_render :: proc(app: ^AppContext, cmdbuf: ^sdl.GPUCommandBuffer, colorTargetInfo: ^sdl.GPUColorTargetInfo, depthTargetInfo: ^sdl.GPUDepthStencilTargetInfo) {
	gfx := &app.graphics
	render_pass := sdl.BeginGPURenderPass(cmdbuf, colorTargetInfo, 1, depthTargetInfo)
	
	if !app.wireframe do sdl.BindGPUGraphicsPipeline(render_pass, gfx.blinn_phong)
	else do sdl.BindGPUGraphicsPipeline(render_pass, gfx.blinn_phong_wire)
	sdl.SetGPUViewport(render_pass, {0,0,f32(app.pixel_size.x),f32(app.pixel_size.y),0,1})
	buffers := []sdl.GPUBufferBinding {
		{ buffer=gfx.vertices, offset=0 },
	}
	indices := sdl.GPUBufferBinding {
		buffer=gfx.indices, offset=0,
	}
	ssbos := []^sdl.GPUBuffer {
		gfx.camera,
	}
	sdl.BindGPUVertexStorageBuffers(render_pass, 0, raw_data(ssbos), u32(len(ssbos)))
	sdl.BindGPUFragmentStorageBuffers(render_pass, 0, raw_data(ssbos), u32(len(ssbos)))
	sdl.BindGPUVertexBuffers(render_pass, 0, raw_data(buffers), u32(len(buffers)))
	sdl.BindGPUIndexBuffer(render_pass, indices, ._32BIT)
	sdl.DrawGPUIndexedPrimitives(render_pass, 3*gfx.indices_count, 1, 0, 0, 0)

	sdl.EndGPURenderPass(render_pass)
}


graphics_quit :: proc(app: ^AppContext) {
	gfx := &app.graphics
	sdl.ReleaseGPUComputePipeline(app.gpu, gfx.prepare_dispatch)
	sdl.ReleaseGPUComputePipeline(app.gpu, gfx.update_stable)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, gfx.blinn_phong)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, gfx.blinn_phong_wire)
	sdl.ReleaseGPUBuffer(app.gpu, gfx.vertices)
	sdl.ReleaseGPUBuffer(app.gpu, gfx.indices)
//	sdl.ReleaseGPUBuffer(app.gpu, gfx.neighbours)
//	sdl.ReleaseGPUBuffer(app.gpu, gfx.indirects)
	sdl.ReleaseGPUBuffer(app.gpu, gfx.camera)
}


graphics_update_camera :: proc(app: ^AppContext, aspect: f32) {
	gfx := &app.graphics

	pitch_rad := hlsl.radians(gfx.cameraPitch)
	yaw_rad := hlsl.radians(gfx.cameraYaw)

	front: hlsl.float3
	front.x = hlsl.cos(pitch_rad) * hlsl.sin(yaw_rad)
	front.y = hlsl.sin(pitch_rad)
	front.z = -hlsl.cos(pitch_rad) * hlsl.cos(yaw_rad)
	front = hlsl.normalize(front)

	target := gfx.cameraData.CameraPosition.xyz + front
	up     := hlsl.float3{0, 1, 0}

	view_mat := hlsl.float4x4(linalg.matrix4_look_at_f32(
		hlsl.float3(gfx.cameraData.CameraPosition.xyz), 
		hlsl.float3(target), 
		hlsl.float3(up),
	))
	proj_mat  := hlsl.float4x4(linalg.matrix4_perspective_f32(hlsl.radians(gfx.cameraFovy), aspect, gfx.cameraNear, gfx.cameraFar))
	model_mat := hlsl.float4x4(1.0) 

	// 5. Combine matrices
	view_proj := proj_mat * view_mat
	mvp       := view_proj * model_mat

	// 6. Assemble the structured data
	gfx.cameraData.ModelMatrix               = model_mat
	gfx.cameraData.ViewMatrix                = view_mat
	gfx.cameraData.ProjectionMatrix          = proj_mat
	gfx.cameraData.ViewProjectionMatrix      = view_proj
	gfx.cameraData.ModelViewProjectionMatrix = mvp
	
	upload_gpu_buffer(app.gpu, gfx.camera, []CameraData{gfx.cameraData})
}
