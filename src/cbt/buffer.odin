package cbt

import sdl "vendor:sdl3"
import "core:mem"


UnifiedBuffer :: struct($T: typeid) {
	data: []T,
	gpuBuffer: ^sdl.GPUBuffer,
	gpuTransferBuffer: ^sdl.GPUTransferBuffer,
	device: ^sdl.GPUDevice,
}


unified_buffer_create :: proc {
	unified_buffer_create_clone_data,
	unified_buffer_create_empty,
}
unified_buffer_create_clone_data :: proc(device: ^sdl.GPUDevice, usage: sdl.GPUBufferUsageFlags, data_copy: []$T, copy_pass: ^sdl.GPUCopyPass) -> (buffer: UnifiedBuffer(T), ok: bool) {
	buffer, ok = unified_buffer_create_empty(device, usage, T, len(data_copy))
	if !ok do return buffer, false
	copy(buffer.data, data_copy)
	if !unified_buffer_upload(&buffer, copy_pass) {
		unified_buffer_destroy(&buffer)
		return buffer, false
	}
	return buffer, true
}
unified_buffer_create_empty :: proc(device: ^sdl.GPUDevice, usage: sdl.GPUBufferUsageFlags, $T: typeid, #any_int capacity: uint) -> (buffer: UnifiedBuffer(T), ok: bool) {
	if device == nil do return
	if capacity <= 0 || size_of(T) <= 0 || usage == {} do return

	bytes := u64(capacity) * u64(size_of(T))
	if bytes > 0xFFFF_FFFF do return

	buffer.device = device
	buffer.data = make([]T, capacity)
	buffer_size_bytes := u32(bytes)
	
	buffer.gpuBuffer = sdl.CreateGPUBuffer(device, {
		usage = usage, size = buffer_size_bytes,
	})
	if buffer.gpuBuffer == nil {
		unified_buffer_destroy(&buffer)
		return buffer, false
	}

	buffer.gpuTransferBuffer = sdl.CreateGPUTransferBuffer(device, {
		usage = .UPLOAD, size = buffer_size_bytes,
	})
	if buffer.gpuTransferBuffer == nil {
		unified_buffer_destroy(&buffer)
		return buffer, false
	}

	return buffer, true
}


unified_buffer_destroy :: proc(buffer: ^UnifiedBuffer($T)) {
	if buffer == nil do return
	if buffer.device != nil {
		if buffer.gpuBuffer != nil {
			sdl.ReleaseGPUBuffer(buffer.device, buffer.gpuBuffer)
		}
		if buffer.gpuTransferBuffer != nil {
			sdl.ReleaseGPUTransferBuffer(buffer.device, buffer.gpuTransferBuffer)
		}
	}
	if buffer.data != nil do delete(buffer.data)
	buffer^ = {}
}


unified_buffer_upload :: proc(buffer: ^UnifiedBuffer($T), copy_pass: ^sdl.GPUCopyPass) -> (ok: bool) {
	if buffer == nil || copy_pass == nil do return false
	if buffer.gpuBuffer == nil || buffer.gpuTransferBuffer == nil do return false
	if len(buffer.data) == 0 do return true

	byte_count := u32(len(buffer.data) * size_of(T))

	mapped := sdl.MapGPUTransferBuffer(buffer.device, buffer.gpuTransferBuffer, true)
	if mapped == nil do return false
	mem.copy(mapped, raw_data(buffer.data), int(byte_count))
	sdl.UnmapGPUTransferBuffer(buffer.device, buffer.gpuTransferBuffer)

	sdl.UploadToGPUBuffer(copy_pass,
		{ transfer_buffer = buffer.gpuTransferBuffer },
		{ buffer = buffer.gpuBuffer, size = byte_count },
		true,
	)

	return true
}
