package main

import "core:mem"
import sdl "vendor:sdl3"


create_gpu_buffer :: proc(
	device: ^sdl.GPUDevice,
	usage: sdl.GPUBufferUsageFlags,
	data: []$T,
) -> (buffer: ^sdl.GPUBuffer) {
	size := len(data) * size_of(T)
	if size == 0 do return nil
	buffer = sdl.CreateGPUBuffer(device, {usage, u32(size), 0})
	upload_gpu_buffer(device, buffer, data)
	return
}

TransferBuffer :: struct {
	gpu: ^sdl.GPUTransferBuffer,
	size: int,
}
transfer: TransferBuffer
upload_gpu_buffer :: proc(
	device: ^sdl.GPUDevice,
	buffer: ^sdl.GPUBuffer,
	data: []$T,
	buffer_offset: u32 = 0,
) -> bool {
	size := len(data) * size_of(T)
	if size == 0 {
		return true
	}

	if transfer.gpu == nil || transfer.size < size {
		if transfer.gpu != nil do sdl.ReleaseGPUTransferBuffer(device, transfer.gpu)
		aligned_size := (size + 1023) & ~cast(type_of(size))1023
		transfer.gpu = sdl.CreateGPUTransferBuffer(device, {
			usage = .UPLOAD,
			size = u32(aligned_size),
		})
		transfer.size = aligned_size
	}
	
	dst := sdl.MapGPUTransferBuffer(device, transfer.gpu, false)
	if dst == nil {
		return false
	}

	mem.copy_non_overlapping(dst, raw_data(data), size)

	sdl.UnmapGPUTransferBuffer(device, transfer.gpu)

	cmd := sdl.AcquireGPUCommandBuffer(device)
	if cmd == nil {
		return false
	}

	copy_pass := sdl.BeginGPUCopyPass(cmd)
	if copy_pass == nil {
		return false
	}

	sdl.UploadToGPUBuffer(
		copy_pass,
		{
			transfer_buffer = transfer.gpu,
			offset = 0,
		},
		{
			buffer = buffer,
			offset = buffer_offset,
			size = u32(size),
		},
		false,
	)

	sdl.EndGPUCopyPass(copy_pass)

	return sdl.SubmitGPUCommandBuffer(cmd)
}
