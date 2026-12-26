package main

import "core:fmt"
import "core:slice"
import "core:strings"
import sdl "vendor:sdl3"
import "core:encoding/json"
import utils "utils"


get_shader_extension :: proc(format: sdl.GPUShaderFormatFlag) -> string {
	#partial switch format {
	case .SPIRV: return ".spv"
	case .MSL:   return ".msl"
	case .DXIL:  return ".dxil"
	}
	return ".???"
}

get_shader_stage :: proc(stage: sdl.GPUShaderStage) -> string {
	switch stage {
	case .VERTEX:   return "vertex"
	case .FRAGMENT: return "fragment"
	}
	return "compute"
}

ShaderInOut :: struct {
	location: u32    `json:"location"`,
	name:     string `json:"name"`,
	type:     string `json:"type"`,
}

GraphicsShaderReflection :: struct {
	entrypoint:       string        `json:"entrypoint"`,
	samplers:         u32           `json:"samplers"`,
	storage_textures: u32           `json:"storage_textures"`,
	storage_buffers:  u32           `json:"storage_buffers"`,
	uniform_buffers:  u32           `json:"uniform_buffers"`,
	inputs:           []ShaderInOut `json:"inputs"`,
	outputs:          []ShaderInOut `json:"outputs"`,
}

ComputeShaderReflection :: struct {
	entrypoint:                 string `json:"entrypoint"`,
	samplers:                   u32    `json:"samplers"`,
	uniform_buffers:            u32    `json:"uniform_buffers"`,
	readonly_storage_textures:  u32    `json:"readonly_storage_textures"`,
	readwrite_storage_textures: u32    `json:"readwrite_storage_textures"`,
	readonly_storage_buffers:   u32    `json:"readonly_storage_buffers"`,
	readwrite_storage_buffers:  u32    `json:"readwrite_storage_buffers"`,
	threadcount_x:              u32    `json:"threadcount_x"`,
	threadcount_y:              u32    `json:"threadcount_y"`,
	threadcount_z:              u32    `json:"threadcount_z"`,
}

parse_graphics_shader_json :: proc(json_path: ..string, allocator := context.allocator) -> (refl: GraphicsShaderReflection, ok: bool) {
	contents, size := utils.load_asset(..json_path)
	if contents == nil do return refl, false
	defer sdl.free(contents)

	refl.entrypoint = "main"

	json_bytes := slice.from_ptr(cast(^byte)contents, int(size))
	err := json.unmarshal(json_bytes, &refl, allocator=allocator)
	return refl, err == nil
}

parse_compute_shader_json :: proc(json_path: ..string, allocator := context.allocator) -> (refl: ComputeShaderReflection, ok: bool) {
	contents, size := utils.load_asset(..json_path)
	if contents == nil do return refl, false
	defer sdl.free(contents)

	refl.entrypoint    = "main"
	refl.threadcount_x = 1
	refl.threadcount_y = 1
	refl.threadcount_z = 1

	json_bytes := slice.from_ptr(cast(^byte)contents, int(size))
	err := json.unmarshal(json_bytes, &refl, allocator=allocator)
	return refl, err == nil
}

load_compute_pipeline :: proc(app: ^AppContext, compute_shader_name: cstring) -> (pipeline: ^sdl.GPUComputePipeline, reflection: ComputeShaderReflection) {
	shader_name := string(compute_shader_name)
	ext := get_shader_extension(app.shader_format)
	
	// Load bytecode
	code_ptr, code_size := utils.load_asset("shaders/compute/", fmt.tprintf("%s%s", shader_name, ext))
	if code_ptr == nil {
		sdl.Log("Failed to load compute shader bytecode: %s", compute_shader_name)
		return
	}
	defer sdl.free(code_ptr)
	sdl.Log(fmt.ctprintf("Loaded %M of compute shader '%s'", code_size, compute_shader_name))

	// Load reflection
	refl, ok := parse_compute_shader_json("shaders/compute/", fmt.tprintf("%s%s", shader_name, ".json"))
	if !ok {
		sdl.Log("Failed to parse compute shader JSON: %s", compute_shader_name)
		return
	}

	entrypoint_c := strings.clone_to_cstring(refl.entrypoint, context.temp_allocator)
	pipeline_info := sdl.GPUComputePipelineCreateInfo{
		code_size                      = code_size,
		code                           = cast(^u8)code_ptr,
		entrypoint                     = entrypoint_c,
		format                         = {app.shader_format},
		num_samplers                   = refl.samplers,
		num_readonly_storage_textures  = refl.readonly_storage_textures,
		num_readonly_storage_buffers   = refl.readonly_storage_buffers,
		num_readwrite_storage_textures = refl.readwrite_storage_textures,
		num_readwrite_storage_buffers  = refl.readwrite_storage_buffers,
		num_uniform_buffers            = refl.uniform_buffers,
		threadcount_x                  = refl.threadcount_x,
		threadcount_y                  = refl.threadcount_y,
		threadcount_z                  = refl.threadcount_z,
	}

	pipeline = sdl.CreateGPUComputePipeline(app.gpu, pipeline_info)
	if pipeline == nil do sdl.Log("Failed to create compute pipeline")
	reflection = refl
	return
}


load_graphics_shader :: proc(app: ^AppContext, graphics_shader_name: cstring, shader_stage: sdl.GPUShaderStage) -> (graphics_shader: ^sdl.GPUShader, reflection: GraphicsShaderReflection) {
	shader_name := string(graphics_shader_name)
	ext := get_shader_extension(app.shader_format)
	stage := get_shader_stage(shader_stage)
	
	code, size := utils.load_asset("shaders/graphics/", shader_name, fmt.tprintf("%s%s", stage, ext))
	if code == nil {
		sdl.Log(fmt.ctprintf("Failed to load {} shader: %s", shader_stage, graphics_shader_name))
		return
	}
	defer sdl.free(code)
	sdl.Log(fmt.ctprintf("Loaded %M of {} shader '%s'", size, shader_stage, graphics_shader_name))

	refl, ok := parse_graphics_shader_json("shaders/graphics/", shader_name, fmt.tprintf("%s%s", stage, ".json"))
	if !ok {
		sdl.Log(fmt.ctprintf("Failed to parse {} JSON: %s", shader_stage, graphics_shader_name))
		return
	}

	entry_c := strings.clone_to_cstring(refl.entrypoint, context.temp_allocator)
	shader_info := sdl.GPUShaderCreateInfo{
		code                 = cast(^u8)code,
		code_size            = size,
		entrypoint           = entry_c,
		format               = {app.shader_format},
		stage                = shader_stage,
		num_samplers         = refl.samplers,
		num_storage_textures = refl.storage_textures,
		num_storage_buffers  = refl.storage_buffers,
		num_uniform_buffers  = refl.uniform_buffers,
	}
	
	shader := sdl.CreateGPUShader(app.gpu, shader_info)
	if shader == nil do sdl.Log(fmt.ctprintf("Failed to create {} shader: %s", shader_stage, graphics_shader_name))
	graphics_shader = shader
	reflection = refl
	return
}


VertexAttributeBinding :: struct {
	buffer_slot:   u32,
	input_location: u32,
}

VertexBufferInputRate :: struct {
	buffer_slot: u32,
	input_rate:   sdl.GPUVertexInputRate,
}


shader_type_to_vertex_format :: proc(type_name: string) -> (
	format: sdl.GPUVertexElementFormat,
	size: u32,
	ok: bool,
) {
	switch type_name {
	case "float":
		return .FLOAT, 4, true
	case "float2":
		return .FLOAT2, 8, true
	case "float3":
		return .FLOAT3, 12, true
	case "float4":
		return .FLOAT4, 16, true

	case "int":
		return .INT, 4, true
	case "int2":
		return .INT2, 8, true
	case "int3":
		return .INT3, 12, true
	case "int4":
		return .INT4, 16, true

	case "uint":
		return .UINT, 4, true
	case "uint2":
		return .UINT2, 8, true
	case "uint3":
		return .UINT3, 12, true
	case "uint4":
		return .UINT4, 16, true

	case "half2":
		return .HALF2, 4, true
	case "half4":
		return .HALF4, 8, true
	}

	return .INVALID, 0, false
}


find_shader_io :: proc(
	ios: []ShaderInOut,
	location: u32,
) -> (^ShaderInOut, bool) {
	for _,i in ios {
		if ios[i].location == location {
			return &ios[i], true
		}
	}

	return nil, false
}


validate_graphics_interface :: proc(
	shader_name: cstring,
	vs: GraphicsShaderReflection,
	fs: GraphicsShaderReflection,
) -> bool {
	if len(vs.outputs) != len(fs.inputs) {
		sdl.Log(
			"Graphics shader '%s': VS output count (%d) does not match FS input count (%d)",
			shader_name,
			len(vs.outputs),
			len(fs.inputs),
		)
		return false
	}

	for vs_output in vs.outputs {
		fs_input, ok := find_shader_io(fs.inputs, vs_output.location)
		if !ok {
			sdl.Log(
				"Graphics shader '%s': VS output location %d (%s) has no matching FS input",
				shader_name,
				vs_output.location,
				vs_output.type,
			)
			return false
		}

		if vs_output.type != fs_input.type {
			sdl.Log(
				"Graphics shader '%s': interface mismatch at location %d: VS outputs %s, FS expects %s",
				shader_name,
				vs_output.location,
				vs_output.type,
				fs_input.type,
			)
			return false
		}
	}

	//for fs_input in fs.inputs {
	//	vs_output, ok := find_shader_io(vs.outputs, fs_input.location)
	//	if !ok {
	//		sdl.Log(
	//			"Graphics shader '%s': FS input location %d (%s) has no matching VS output",
	//			shader_name,
	//			fs_input.location,
	//			fs_input.type,
	//		)
	//		return false
	//	}
	//}

	return true
}


load_graphics_pipeline :: proc(
	app: ^AppContext,
	graphics_shader_name: cstring,

	// Each entry says which vertex buffer supplies a shader input.
	// Example:
	// {buffer_slot=0, input_location=0}
	// {buffer_slot=0, input_location=1}
	vertex_attributes: []VertexAttributeBinding,

	// Input rate for each buffer slot used above.
	vertex_buffer_input_rates: []VertexBufferInputRate,

	// Pipeline state supplied by the programmer.
	primitive_type: sdl.GPUPrimitiveType,
	rasterizer_state: sdl.GPURasterizerState,
	multisample_state: sdl.GPUMultisampleState,
	depth_stencil_state: sdl.GPUDepthStencilState,

	// Render target state supplied by the programmer.
	color_target_descriptions: []sdl.GPUColorTargetDescription,
	depth_stencil_format: sdl.GPUTextureFormat,
	has_depth_stencil_target: bool,

	props: sdl.PropertiesID=0,
) -> (
	pipeline: ^sdl.GPUGraphicsPipeline,
	reflection_vs, reflection_fs: GraphicsShaderReflection,
) {
	vert_shader, refl_vs := load_graphics_shader(
		app,
		graphics_shader_name,
		.VERTEX,
	)
	if vert_shader == nil {
		return
	}
	defer sdl.ReleaseGPUShader(app.gpu, vert_shader)

	frag_shader, refl_fs := load_graphics_shader(
		app,
		graphics_shader_name,
		.FRAGMENT,
	)
	if frag_shader == nil {
		return
	}
	defer sdl.ReleaseGPUShader(app.gpu, frag_shader)

	reflection_vs = refl_vs
	reflection_fs = refl_fs

	// -------------------------------------------------------------------------
	// Validate VS -> FS interface
	// -------------------------------------------------------------------------

	if !validate_graphics_interface(
		graphics_shader_name,
		refl_vs,
		refl_fs,
	) {
		return
	}

	// -------------------------------------------------------------------------
	// Validate fragment outputs against color target count.
	// Only count is enforced; formats/blend state remain programmer-controlled.
	// -------------------------------------------------------------------------

	if len(refl_fs.outputs) != len(color_target_descriptions) {
		sdl.Log(
			"Graphics shader '%s': fragment shader has %d outputs, but pipeline has %d color targets",
			graphics_shader_name,
			len(refl_fs.outputs),
			len(color_target_descriptions),
		)
		return
	}

	// -------------------------------------------------------------------------
	// Validate vertex attribute bindings.
	// -------------------------------------------------------------------------

	if len(vertex_attributes) != len(refl_vs.inputs) {
		sdl.Log(
			"Graphics shader '%s': vertex shader has %d inputs, but %d attribute bindings were supplied",
			graphics_shader_name,
			len(refl_vs.inputs),
			len(vertex_attributes),
		)
		return
	}

	// Every shader input must occur exactly once.
	for binding, i in vertex_attributes {
		for j in 0..<i {
			if vertex_attributes[j].input_location == binding.input_location {
				sdl.Log(
					"Graphics shader '%s': duplicate vertex input location %d",
					graphics_shader_name,
					binding.input_location,
				)
				return
			}
		}

		_, ok := find_shader_io(refl_vs.inputs, binding.input_location)
		if !ok {
			sdl.Log(
				"Graphics shader '%s': vertex input location %d does not exist in the vertex shader",
				graphics_shader_name,
				binding.input_location,
			)
			return
		}
	}

	// Check that every reflected input has a binding.
	for input in refl_vs.inputs {
		found := false

		for binding in vertex_attributes {
			if binding.input_location == input.location {
				found = true
				break
			}
		}

		if !found {
			sdl.Log(
				"Graphics shader '%s': vertex input location %d (%s) has no vertex buffer binding",
				graphics_shader_name,
				input.location,
				input.type,
			)
			return
		}
	}

	// -------------------------------------------------------------------------
	// Determine unique vertex buffers.
	// -------------------------------------------------------------------------

	num_vertex_buffers := 0

	for binding, i in vertex_attributes {
		found := false

		for j in 0..<i {
			if vertex_attributes[j].buffer_slot == binding.buffer_slot {
				found = true
				break
			}
		}

		if !found {
			num_vertex_buffers += 1
		}
	}

	vertex_buffer_descriptions := make(
		[]sdl.GPUVertexBufferDescription,
		num_vertex_buffers,
		allocator=context.temp_allocator,
	)

	sdl_vertex_attributes := make(
		[]sdl.GPUVertexAttribute,
		len(vertex_attributes),
		allocator=context.temp_allocator,
	)

	vertex_buffer_count := 0

	for binding, i in vertex_attributes {
		input, _ := find_shader_io(refl_vs.inputs, binding.input_location)
	
		format, size, ok := shader_type_to_vertex_format(input.type)
		if !ok {
			sdl.Log(
				"Graphics shader '%s': unsupported vertex input type '%s' at location %d",
				graphics_shader_name,
				input.type,
				input.location,
			)
			return
		}
	
		buffer_index := -1
	
		for j in 0..<vertex_buffer_count {
			if vertex_buffer_descriptions[j].slot == binding.buffer_slot {
				buffer_index = j
				break
			}
		}
	
		if buffer_index < 0 {
			buffer_index = vertex_buffer_count
			vertex_buffer_count += 1
	
			input_rate := sdl.GPUVertexInputRate(.VERTEX)
			rate_found := false
	
			for rate in vertex_buffer_input_rates {
				if rate.buffer_slot == binding.buffer_slot {
					if rate_found {
						sdl.Log(
							"Graphics shader '%s': duplicate input-rate specification for vertex buffer slot %d",
							graphics_shader_name,
							binding.buffer_slot,
						)
						return
					}
	
					input_rate = rate.input_rate
					rate_found = true
				}
			}
	
			vertex_buffer_descriptions[buffer_index] = sdl.GPUVertexBufferDescription{
				slot               = binding.buffer_slot,
				pitch              = 0,
				input_rate         = input_rate,
				instance_step_rate = 0,
			}
		}
	
		offset := vertex_buffer_descriptions[buffer_index].pitch
	
		sdl_vertex_attributes[i] = sdl.GPUVertexAttribute{
			location    = binding.input_location,
			buffer_slot = binding.buffer_slot,
			format      = format,
			offset      = offset,
		}
	
		vertex_buffer_descriptions[buffer_index].pitch += size
	}

	// -------------------------------------------------------------------------
	// Build SDL vertex input state.
	// -------------------------------------------------------------------------

	vertex_input_state := sdl.GPUVertexInputState{
		vertex_buffer_descriptions = raw_data(vertex_buffer_descriptions),
		num_vertex_buffers         = u32(vertex_buffer_count),
		vertex_attributes          = raw_data(sdl_vertex_attributes),
		num_vertex_attributes      = u32(len(sdl_vertex_attributes)),
	}

	// -------------------------------------------------------------------------
	// Build target info.
	// -------------------------------------------------------------------------

	target_info := sdl.GPUGraphicsPipelineTargetInfo{
		color_target_descriptions = raw_data(color_target_descriptions),
		num_color_targets         = u32(len(color_target_descriptions)),
		depth_stencil_format      = depth_stencil_format,
		has_depth_stencil_target  = has_depth_stencil_target,
	}

	// -------------------------------------------------------------------------
	// Create pipeline.
	// -------------------------------------------------------------------------

	pipeline_info := sdl.GPUGraphicsPipelineCreateInfo{
		vertex_shader       = vert_shader,
		fragment_shader     = frag_shader,
		vertex_input_state  = vertex_input_state,
		primitive_type      = primitive_type,
		rasterizer_state    = rasterizer_state,
		multisample_state   = multisample_state,
		depth_stencil_state = depth_stencil_state,
		target_info         = target_info,
		props               = props,
	}

	pipeline = sdl.CreateGPUGraphicsPipeline(app.gpu, pipeline_info)

	if pipeline == nil {
		sdl.Log(
			"Failed to create graphics pipeline '%s'",
			graphics_shader_name,
		)
	}

	return
}
