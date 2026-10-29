package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import sdl "vendor:sdl3"
import img "vendor:sdl3/image"
import im "shared:imgui"
import vk "vendor:vulkan"

basepath,   prefpath:   string
basepath_c, prefpath_c: cstring

ret_path :: proc(prefix: string, path: ..string, allocator := context.temp_allocator) -> string {
	out0, _ := os.join_path(path,           allocator=context.allocator)
	out1, _ := os.join_path({prefix, out0}, allocator=context.allocator)
	out2, _ := os.get_absolute_path(out1,   allocator=allocator)
	delete(out0)
	delete(out1)
	return out2
}
get_base_path_string :: proc(asset_path: ..string, allocator := context.temp_allocator) -> string {
	if basepath == "" {
		basepath_c = sdl.GetBasePath()
		if basepath_c != nil do basepath = string(basepath_c)
	}
	return ret_path(basepath, ..asset_path, allocator=allocator)
}
get_base_path_cstring :: proc(asset_path: ..string, allocator := context.temp_allocator) -> cstring {
	out := get_base_path_string(..asset_path, allocator=context.allocator)
	out_c := strings.clone_to_cstring(out, allocator=allocator)
	delete(out)
	return out_c
}
get_pref_path_string :: proc(asset_path: ..string, allocator := context.temp_allocator) -> string {
	if prefpath == "" {
		prefpath_c = sdl.GetPrefPath(ORGANISATION, TITLE)
		if prefpath_c != nil do prefpath = string(prefpath_c)
	}
	return ret_path(prefpath, ..asset_path, allocator=allocator)
}
get_pref_path_cstring :: proc(asset_path: ..string, allocator := context.temp_allocator) -> cstring {
	out := get_pref_path_string(..asset_path, allocator=context.allocator)
	out_c := strings.clone_to_cstring(out, allocator=allocator)
	delete(out)
	return out_c
}



ASTCHeader :: struct {
	magic: [4]u8,
	blockX: u8,
	blockY: u8,
	blockZ: u8,
	dimX: [3]u8,
	dimY: [3]u8,
	dimZ: [3]u8,
}

DDS_PIXELFORMAT :: struct {
	dwSize: i32,
	dwFlags: i32,
	dwFourCC: i32,
	dwRGBBitCount: i32,
	dwRBitMask: i32,
	dwGBitMask: i32,
	dwBBitMask: i32,
	dwABitMask: i32,
}

DDS_HEADER :: struct {
	dwMagic: i32,
	dwSize: i32,
	dwFlags: i32,
	dwHeight: i32,
	dwWidth: i32,
	dwPitchOrLinearSize: i32,
	dwDepth: i32,
	dwMipMapCount: i32,
	dwReserved1: [11]i32,
	ddspf: DDS_PIXELFORMAT,
	dwCaps: i32,
	dwCaps2: i32,
	dwCaps3: i32,
	dwCaps4: i32,
	dwReserved2: i32,
}

DDS_HEADER_DXT10 :: struct {
	dxgiFormat: i32,
	resourceDimension: i32,
	miscFlag: u32,
	arraySize: u32,
	miscFlags2: u32,
}

load_asset :: proc(asset_path: ..string) -> (contents: rawptr, file_size: uint) {
	full_path := get_base_path_cstring(..asset_path, allocator=context.allocator)
	contents = sdl.LoadFile(full_path, &file_size)
	delete(full_path)
	return
}

Image :: struct {
	gpu: ^sdl.GPUTexture,
	using _: struct #raw_union {
		size: [2]i32,
		using _: struct { width, height: i32},
	},
	ref: im.TextureRef,
}

load_image :: proc(device: ^sdl.GPUDevice, asset_path: ..string) -> (image: Image, ok: bool) {
	full_path := get_base_path_cstring(..asset_path, allocator=context.allocator)
	defer delete(full_path)

	cmd := sdl.AcquireGPUCommandBuffer(device)
	if cmd == nil do return {}, false
	copy_pass := sdl.BeginGPUCopyPass(cmd)
	if copy_pass == nil do return {}, false

	image.gpu = img.LoadGPUTexture(device, copy_pass, full_path, &image.width, &image.height)
	if image.gpu == nil do return {}, false
	image.ref = {_TexID=(cast(im.TextureID)cast(uintptr)(image.gpu))}

	sdl.EndGPUCopyPass(copy_pass)
	ok = sdl.SubmitGPUCommandBuffer(cmd)
	return
}

load_ASTC_image :: proc(asset_path: ..string) -> (data: []byte, width, height, data_length: i32) {
	fileContents, fileSize := load_asset(..asset_path)
	if fileContents == nil {
		sdl.assert("Could not load ASTC image!"!="")
		return
	}

	header := cast(^ASTCHeader)fileContents
	if header.magic[0] != 0x13 || header.magic[1] != 0xAB || header.magic[2] != 0xA1 || header.magic[3] != 0x5C {
		sdl.assert("Bad magic number!"!="")
		return
	}

	// Get the image dimensions in texels
	width  = i32(header.dimX[0]) + (i32(header.dimX[1]) << 8) + (i32(header.dimX[2]) << 16)
	height = i32(header.dimY[0]) + (i32(header.dimY[1]) << 8) + (i32(header.dimY[2]) << 16)

	// Get the size of the texture data
	block_count_x := (width  + i32(header.blockX) - 1) / i32(header.blockX)
	block_count_y := (height + i32(header.blockY) - 1) / i32(header.blockY)
	data_length = block_count_x * block_count_y * 16
	if data_length > i32(fileSize) {
		data_length = i32(fileSize)
		sdl.Log("Prevented reading data bigger than the loaded file!")
	}

	data = slice.clone(slice.from_ptr(cast(^byte)(uintptr(fileContents) + size_of(ASTCHeader)), int(data_length)))
	return
}

load_DDS_image :: proc(asset_path: ..string, format: sdl.GPUTextureFormat = .BC3_RGBA_UNORM) -> (data: []byte, width, height, data_length: i32) {
	fileContents, fileSize := load_asset(..asset_path)
	if fileContents == nil {
		sdl.assert("Could not load DDS image!"!="")
		return
	}

	header := cast(^DDS_HEADER)fileContents
	if header.dwMagic != 0x20534444 {
		sdl.assert("Bad magic number!"!="")
		return
	}

	hasDX10Header := header.ddspf.dwFlags == 0x4 && header.ddspf.dwFourCC == 0x30315844

	width       = header.dwWidth
	height      = header.dwHeight
	data_length = header.dwPitchOrLinearSize
	if data_length > i32(fileSize) {
		data_length = i32(fileSize)
		sdl.Log("Prevented reading data bigger than the loaded file!")
	}

	data = slice.clone(slice.from_ptr(cast(^byte)(uintptr(fileContents) + size_of(DDS_HEADER) + (hasDX10Header ? size_of(DDS_HEADER_DXT10) : 0)), int(data_length)))
	return
}



create_gpu :: proc(device_name: cstring = "vulkan") -> (gpu: ^sdl.GPUDevice, ok: bool) {
	props := sdl.CreateProperties()
	defer sdl.DestroyProperties(props)
	sdl.SetBooleanProperty(props, sdl.PROP_GPU_DEVICE_CREATE_DEBUGMODE_BOOLEAN, true       )
	sdl.SetBooleanProperty(props, sdl.PROP_GPU_DEVICE_CREATE_VERBOSE_BOOLEAN,   true       )
	sdl.SetStringProperty( props, sdl.PROP_GPU_DEVICE_NAME_STRING,              device_name)

	switch device_name {
	case "vulkan": {
		sdl.SetBooleanProperty(props, sdl.PROP_GPU_DEVICE_CREATE_SHADERS_SPIRV_BOOLEAN, true)
		chosen_features := vk.PhysicalDeviceVulkan11Features {
			sType = vk.StructureType.PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
			pNext = nil,
			shaderDrawParameters = true,
		}
		opts := sdl.GPUVulkanOptions {
			vulkan_api_version = vk.MAKE_VERSION(1, 4, 0),
			feature_list = &chosen_features,
			vulkan_10_physical_device_features = nil,
			device_extension_count = 0,
			device_extension_names = nil,
			instance_extension_count = 0,
			instance_extension_names = nil,
		}
		sdl.SetPointerProperty(props, sdl.PROP_GPU_DEVICE_CREATE_VULKAN_OPTIONS_POINTER, &opts)
	}
	case "direct3d12": {
		sdl.SetBooleanProperty(props, sdl.PROP_GPU_DEVICE_CREATE_SHADERS_DXIL_BOOLEAN, true)
	}
	case "metal": {
		sdl.SetBooleanProperty(props, sdl.PROP_GPU_DEVICE_CREATE_SHADERS_MSL_BOOLEAN, true)
	}
	case: {
		sdl.Log(fmt.ctprintf("Failed to create {} GPU Device with unknown driver.", device_name))
		return
	}
	}
	
	gpu = sdl.CreateGPUDeviceWithProperties(props)
	ok = gpu != nil
	if !ok do sdl.Log(fmt.ctprintf("Failed to create {} GPU Device with props.", device_name))
	return
}



// The renderer requires D32_FLOAT for hardware depth and keeps a separate
// R32_FLOAT color attachment for sampling. D32 therefore does not need sampler usage.
choose_depth_format :: proc(device: ^sdl.GPUDevice) -> (format: sdl.GPUTextureFormat, ok: bool) {
	if sdl.GPUTextureSupportsFormat(device, .D32_FLOAT, .D2, {.DEPTH_STENCIL_TARGET}) {
		return .D32_FLOAT, true
	}
	return .INVALID, false
}

rgb_3 :: proc(r,g,b: int) -> [3]f32 {
	return {f32(r),f32(g),f32(b)}/255.0
}
rgb_4 :: proc(r,g,b: int, a: int=255) -> [4]f32 {
	return {f32(r),f32(g),f32(b),f32(a)}/255.0
}
rgb :: proc {
	rgb_3,
	rgb_4,
}
