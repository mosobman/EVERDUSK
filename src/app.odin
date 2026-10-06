package main

import "core:math/linalg/hlsl"
import "core:fmt"
import "core:time"
import sdl "vendor:sdl3"
import mix "vendor:sdl3/mixer"
import img "vendor:sdl3/image"
import im "shared:imgui"
import "shared:imgui/imgui_impl_sdl3"
import "shared:imgui/imgui_impl_sdlgpu3"

TITLE      :: "MOONLAND"
VERSION    :: "0.1.0"
IDENTIFIER :: "mos.odin.moonland"
WIDTH  :: (HEIGHT*16)/9
HEIGHT :: 720
OFFSCREEN :: [2]f32{-999, -999}


AppContext :: struct {
	window: ^sdl.Window,
	size: [2]i32,
	pixel_size: [2]i32,
	audioDevice: sdl.AudioDeviceID,
	mixer: ^mix.Mixer,
	track: ^mix.Track,
	app_quit: sdl.AppResult,

	start: time.Tick,
	tick: time.Tick,

	mouse_down: bool,
	mouse_pos, mouse_rel: [2]f32,
	mouse_scroll: f32,
	finger_count: i32,

	gpu: ^sdl.GPUDevice,
	shader_format: sdl.GPUShaderFormatFlag,
	swapchain_format: sdl.GPUTextureFormat,
	depth_format: sdl.GPUTextureFormat,
	depth_texture: ^sdl.GPUTexture,
	present_mode: sdl.GPUPresentMode,

	wireframe: bool,

	graphics_pipelines: map[string]^sdl.GPUGraphicsPipeline,
	compute_pipelines: map[string]^sdl.GPUComputePipeline,
}


app_init :: proc(appstate: ^^AppContext, argc: i32, argv: [^]cstring) -> sdl.AppResult {
	// Setup the Application data
	app := new(AppContext)
	app.graphics_pipelines = make(type_of(app.graphics_pipelines))
	app.compute_pipelines = make(type_of(app.compute_pipelines))
	appstate^ = app
	app^ = { app_quit = .CONTINUE, size={WIDTH, HEIGHT}, start=time.tick_now() }
	app.tick = app.start
	// Initialisation
	_=sdl.SetAppMetadata(TITLE, VERSION, IDENTIFIER)
	if !sdl.Init({.VIDEO, .AUDIO}) do return Fail("Failed to initialise SDL3")
	sdl.Log("Initialised SDL3")
	if !mix.Init() do return Fail("Failed to initialise SDL3_mixer")
	sdl.Log("Initialised SDL3_mixer")

	// Create a GPU device
	driver := load_and_set_driver()
	sdl.Log("Selected GPU driver: %s", driver)
	gpu, ok := create_gpu(driver)
	app.gpu = gpu
	if app.gpu == nil || !ok do return Fail("Failed to create GPU device")
	sdl.Log("Created GPU device!")

	// Create a window
	windowProps := sdl.CreateProperties()
	defer sdl.DestroyProperties(windowProps)
	sdl.SetStringProperty(windowProps, sdl.PROP_WINDOW_CREATE_TITLE_STRING, TITLE)
	sdl.SetNumberProperty(windowProps, sdl.PROP_WINDOW_CREATE_X_NUMBER, i64(sdl.WINDOWPOS_CENTERED))
	sdl.SetNumberProperty(windowProps, sdl.PROP_WINDOW_CREATE_Y_NUMBER, i64(sdl.WINDOWPOS_CENTERED))
	sdl.SetNumberProperty(windowProps, sdl.PROP_WINDOW_CREATE_WIDTH_NUMBER, WIDTH)
	sdl.SetNumberProperty(windowProps, sdl.PROP_WINDOW_CREATE_HEIGHT_NUMBER, HEIGHT)
	sdl.SetBooleanProperty(windowProps, sdl.PROP_WINDOW_CREATE_RESIZABLE_BOOLEAN, true)
	sdl.SetBooleanProperty(windowProps, sdl.PROP_WINDOW_CREATE_HIGH_PIXEL_DENSITY_BOOLEAN, true)
	sdl.SetBooleanProperty(windowProps, sdl.PROP_WINDOW_CREATE_HIDDEN_BOOLEAN, true)
	when ODIN_PLATFORM_SUBTARGET == .iPhone {
		sdl.SetBooleanProperty(windowProps, sdl.PROP_WINDOW_CREATE_FULLSCREEN_BOOLEAN, true)
		sdl.SetBooleanProperty(windowProps, sdl.PROP_WINDOW_CREATE_BORDERLESS_BOOLEAN, true)
	}
	app.window = sdl.CreateWindowWithProperties(windowProps)
	sdl.Log("Created window!")
	if app.window == nil do return Fail("Failed to create app window")
	if !sdl.ClaimWindowForGPUDevice(app.gpu, app.window) {
		return Fail(fmt.caprintf("Failed to claim window for GPU device: %s", sdl.GetError()))
	}
	sdl.Log("Claimed window for GPU device!")

	if !sdl.SetHint(sdl.HINT_TOUCH_MOUSE_EVENTS, "0") && ODIN_PLATFORM_SUBTARGET == .iPhone do Fail("Failed to disable synthetic mouse event handling")
	if !sdl.SetHint(sdl.HINT_MOUSE_TOUCH_EVENTS, "0") && ODIN_PLATFORM_SUBTARGET == .iPhone do Fail("Failed to disable synthetic touch event handling")

	active_driver := sdl.GetGPUDeviceDriver(app.gpu)
	if active_driver == nil do return Fail("Failed to detect active driver for GPU device")
	driver_name := string(active_driver)
	switch driver_name {
	case "vulkan":
		app.shader_format = .SPIRV
	case "direct3d12":
		app.shader_format = .DXIL
	case "metal":
		app.shader_format = .MSL
	case:
		return Fail(fmt.caprintf("Unknown active GPU driver: %s", driver_name))
	}
	sdl.Log(fmt.ctprintf("Detected active GPU driver: {}", driver_name))

	support_log("GPU Supports .IMMEDIATE presentation", sdl.WindowSupportsGPUPresentMode(app.gpu, app.window, .IMMEDIATE))
	support_log("GPU Supports .MAILBOX presentation",   sdl.WindowSupportsGPUPresentMode(app.gpu, app.window, .MAILBOX  ))
	support_log("GPU Supports .VSYNC presentation",     sdl.WindowSupportsGPUPresentMode(app.gpu, app.window, .VSYNC    ))
	app.present_mode = .VSYNC
	sdl.Log(fmt.ctprintf("Presentation mode selected: {}", app.present_mode))
	if !sdl.SetGPUSwapchainParameters(app.gpu, app.window, .SDR, app.present_mode) do sdl.Log("Failed to set swapchain parameters!")
	else do sdl.Log("Set swapchain parameters!")
	app.swapchain_format = sdl.GetGPUSwapchainTextureFormat(app.gpu, app.window)
	if app.swapchain_format == .INVALID do return Fail("Failed to get swapchain format")
	sdl.Log(fmt.ctprintf("Detected swapchain format: {}", app.swapchain_format))
	support_log("GPU Supports .D32_FLOAT depth format", sdl.GPUTextureSupportsFormat(app.gpu, .D32_FLOAT, .D2, {.DEPTH_STENCIL_TARGET}))
	support_log("GPU Supports .D24_UNORM depth format", sdl.GPUTextureSupportsFormat(app.gpu, .D24_UNORM, .D2, {.DEPTH_STENCIL_TARGET}))
	support_log("GPU Supports .D16_UNORM depth format", sdl.GPUTextureSupportsFormat(app.gpu, .D16_UNORM, .D2, {.DEPTH_STENCIL_TARGET}))
	app.depth_format, ok = choose_depth_format(app.gpu)
	if app.depth_format == .INVALID || !ok do sdl.Log("No supported depth texture format found")
	sdl.Log(fmt.ctprintf("Selected depth format: {}", app.depth_format))
	
	gui_setup(app)
	
	appIcon := img.Load(get_full_path_cstring("AppIcon.png"))
	sdl.SetWindowIcon(app.window, appIcon)

	// initialise SDL Mixer
	app.audioDevice = sdl.AUDIO_DEVICE_DEFAULT_PLAYBACK
	app.mixer = mix.CreateMixerDevice(app.audioDevice, nil)
	if app.mixer == nil do return Fail("Failed to create mixer device")

	app.track = mix.CreateTrack(app.mixer)

	// Load the music
	music := mix.LoadAudio(app.mixer, get_full_path_cstring("astroneer-main-menu.mp3"), false)
	if music == nil do return Fail("Failed to load audio")

	// Play the music
	if !mix.SetTrackAudio(app.track, music) do return Fail("Failed to set track audio")
	if !mix.PlayTrack(app.track, 0) do return Fail("Failed to play track")
	if !mix.SetTrackLoops(app.track, -1) do return Fail("Failed to set track loops")

	// Print some information about the window
	sdl.ShowWindow(app.window)
	{
		sdl.GetWindowSize(app.window, &app.size.x, &app.size.y)
		sdl.GetWindowSizeInPixels(app.window, &app.pixel_size.x, &app.pixel_size.y)
		sdl.Log("Window size: %ix%i", app.size.x, app.size.y)
		sdl.Log("Backbuffer size: %ix%i", app.pixel_size.x, app.pixel_size.y)
		if app.size != app.pixel_size {
			sdl.Log("This is a highdpi environment.")
		}
	}

	sdl.Log("Creating Depth Texture")
	update_depth_texture(app)
	sdl.Log("Finished Depth Texture")
	
	sdl.Log("Application started successfully!")

	hello,_:=load_compute_pipeline(app, "hello")
	world,_,_:=load_graphics_pipeline(app, "world",
		{
			{0, 0},
			{0, 1},
		},
		{
			{0, .VERTEX},
		},
		.TRIANGLELIST,
		{
			fill_mode=.FILL,
			cull_mode=.NONE,
			front_face=.COUNTER_CLOCKWISE,
		},
		{
			sample_count=._1,
		},
		{
			compare_op=.LESS,
			enable_depth_test =true,
			enable_depth_write=true,
		},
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
	pixel,_,_:=load_graphics_pipeline(app, "pixel",
		{},
		{},
		.TRIANGLELIST,
		{
			fill_mode=.FILL,
			cull_mode=.NONE,
			front_face=.COUNTER_CLOCKWISE,
		},
		{
			sample_count=._1,
		},
		{
			compare_op=.LESS,
			enable_depth_test =true,
			enable_depth_write=true,
		},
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
	app.graphics_pipelines["triangle"],_,_=load_graphics_pipeline(app, "triangle",
		{},
		{},
		.TRIANGLELIST,
		{
			fill_mode=.FILL,
			cull_mode=.NONE,
			front_face=.COUNTER_CLOCKWISE,
		},
		{
			sample_count=._1,
		},
		{
			compare_op=.LESS,
			enable_depth_test =true,
			enable_depth_write=true,
		},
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
	
	app.graphics_pipelines["triangle-line"],_,_=load_graphics_pipeline(app, "triangle",
		{},
		{},
		.TRIANGLELIST,
		{
			fill_mode=.LINE,
			cull_mode=.NONE,
			front_face=.COUNTER_CLOCKWISE,
		},
		{
			sample_count=._1,
		},
		{
			compare_op=.LESS,
			enable_depth_test =true,
			enable_depth_write=true,
		},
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
	sdl.ReleaseGPUComputePipeline(app.gpu, hello)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, world)
	sdl.ReleaseGPUGraphicsPipeline(app.gpu, pixel)
	free_all(context.temp_allocator)

	return .CONTINUE
}

app_event :: proc(app: ^AppContext, event: ^sdl.Event) -> sdl.AppResult {
	imgui_impl_sdl3.ProcessEvent(event)
	#partial switch event.type {
	case .QUIT: {
		app.app_quit = .SUCCESS
	}
	case .KEY_UP: {
		if event.key.key == sdl.K_ESCAPE {
			nevent := sdl.Event{ type = .QUIT }
			_=sdl.PushEvent(&nevent)
		}
	}
	case .WINDOW_RESIZED: {
		sdl.GetWindowSize(app.window, &app.size.x, &app.size.y)
		sdl.GetWindowSizeInPixels(app.window, &app.pixel_size.x, &app.pixel_size.y)
		if !update_depth_texture(app) do app.app_quit = .FAILURE
	}
	case .MOUSE_BUTTON_DOWN: {
		if event.button.button == sdl.BUTTON_LEFT {
			app.mouse_down = true
		}
	}
	case .MOUSE_BUTTON_UP: {
		if event.button.button == sdl.BUTTON_LEFT {
			app.mouse_down = false
		}
	}
	case .MOUSE_MOTION: {
		app.mouse_rel = {
			event.motion.xrel,
			event.motion.yrel,
		}
		app.mouse_pos = {
			event.motion.x,
			event.motion.y,
		}
	}
	case .MOUSE_WHEEL: {
		app.mouse_scroll = event.wheel.y
	}
	case .WINDOW_MOUSE_LEAVE: {
		app.mouse_pos = OFFSCREEN
	}
	case .PINCH_UPDATE: {
		p := cast(^RealPinchFingerEvent)event
		app.mouse_scroll = hlsl.log(p.scale) / hlsl.log(f32(1.1))
	}
	case .FINGER_DOWN: {
		app.finger_count += 1
		app.mouse_down = app.finger_count == 2
	}
	case .FINGER_MOTION: {
		app.mouse_rel = [2]f32{
			event.tfinger.dx,
			event.tfinger.dy,
		}
		app.mouse_pos = {
			event.tfinger.x,
			event.tfinger.y,
		}
	}
	case .FINGER_UP, .FINGER_CANCELED: {
		app.finger_count = max(0, app.finger_count-1)
		app.mouse_down = app.finger_count == 2
		if app.finger_count == 0 do app.mouse_pos = OFFSCREEN
	}
	}

	return .CONTINUE
}
RealPinchFingerEvent :: struct {
	using common: sdl.CommonEvent,
	scale: f32,             /**< The scale change since the last SDL_EVENT_PINCH_UPDATE. Scale < 1 is "zoom out". Scale > 1 is "zoom in". */
	windowID: sdl.WindowID, /**< The window underneath the finger, if any */
	span_x: f32,            /**< On mobile devices for BEGIN and UPDATE events, the average X distance between each of the pointers forming the pinch in window coordinates.  Otherwise, -1. */
	span_y: f32,            /**< On mobile devices for BEGIN and UPDATE events, the average Y distance between each of the pointers forming the pinch in window coordinates.  Otherwise, -1. */
	focus_x: f32,           /**< On mobile devices for BEGIN and UPDATE events, the X coordinate of the current gesture's focal point in window coordinates.  Otherwise, -1. */
	focus_y: f32,           /**< On mobile devices for BEGIN and UPDATE events, the Y coordinate of the current gesture's focal point in window coordinates.  Otherwise, -1. */
}

app_iterate :: proc(app: ^AppContext) -> sdl.AppResult {
	// Calculate a background color
	//dt := time.duration_seconds(time.tick_since(app.tick))
	//pdt := f32(min(1.0/60.0, dt))
	app.tick = time.tick_now()
	//times := f64(sdl.GetTicks()) / 1000.0
	gui_render(app)
	draw_data := im.GetDrawData()
	
	// Render
	cmdbuf := sdl.AcquireGPUCommandBuffer(app.gpu)
	if cmdbuf == nil {
		sdl.Log("AcquireGPUCommandBuffer failed: %s", sdl.GetError())
		return .FAILURE
	}

	swapchainTexture: ^sdl.GPUTexture
	if !sdl.WaitAndAcquireGPUSwapchainTexture(cmdbuf, app.window, &swapchainTexture, nil, nil) {
		sdl.Log("WaitAndAcquireGPUSwapchainTexture failed: %s", sdl.GetError())
		return .FAILURE
	}

	if swapchainTexture != nil {
		{ // World Render Pass
			colorTargetInfo := sdl.GPUColorTargetInfo {
				texture = swapchainTexture,
				clear_color = { 0.5, 0.7, 0.9, 1.0 },
				load_op = .CLEAR,
				store_op = .STORE,
			}
			depthTargetInfo := sdl.GPUDepthStencilTargetInfo {
				texture = app.depth_texture,
				clear_depth = 1.0,
				load_op = .CLEAR,
				store_op = .DONT_CARE,
				stencil_load_op = .DONT_CARE,
				stencil_store_op = .DONT_CARE,
			}
			render_pass := sdl.BeginGPURenderPass(cmdbuf, &colorTargetInfo, 1, &depthTargetInfo)
	
			// Draw Here...
			if !app.wireframe do sdl.BindGPUGraphicsPipeline(render_pass, app.graphics_pipelines["triangle"])
			else do sdl.BindGPUGraphicsPipeline(render_pass, app.graphics_pipelines["triangle-line"])
			sdl.SetGPUViewport(render_pass, {0,0,f32(app.pixel_size.x),f32(app.pixel_size.y),0,1})
			sdl.DrawGPUPrimitives(render_pass, 6, 1, 0, 0)
	
			sdl.EndGPURenderPass(render_pass)
		}
		{ // GUI Render Pass
			imgui_impl_sdlgpu3.PrepareDrawData(draw_data, cmdbuf)
			ui_color_target := sdl.GPUColorTargetInfo{
				texture = swapchainTexture,
				load_op = .LOAD,
				store_op = .STORE,
			}
			
			ui_pass := sdl.BeginGPURenderPass(cmdbuf, &ui_color_target, 1, nil)
			imgui_impl_sdlgpu3.RenderDrawData(draw_data, cmdbuf, ui_pass)
			sdl.EndGPURenderPass(ui_pass)
		}
	}

	if !sdl.SubmitGPUCommandBuffer(cmdbuf) {
		sdl.Log("Failed to submit GPU command buffer")
	}
	
	im.UpdatePlatformWindows()
	im.RenderPlatformWindowsDefault()
	free_all(context.temp_allocator)
	app.mouse_rel = {0.0, 0.0}
	app.mouse_scroll = 0.0

	return app.app_quit
}

app_quit :: proc(app: ^AppContext, result: sdl.AppResult) {
	sdl.Log("Quitting...")
	if app != nil {
		_=sdl.WaitForGPUIdle(app.gpu)
		gui_cleanup()
		for _,pipeline in app.graphics_pipelines do sdl.ReleaseGPUGraphicsPipeline(app.gpu, pipeline)
		for _,pipeline in app.compute_pipelines  do sdl.ReleaseGPUComputePipeline(app.gpu,  pipeline)
		sdl.ReleaseGPUTexture(app.gpu, app.depth_texture)
		sdl.ReleaseWindowFromGPUDevice(app.gpu, app.window)
		sdl.DestroyWindow(app.window)
		sdl.DestroyGPUDevice(app.gpu)

		// Prevent the music from abruptly ending.
		_ = mix.StopTrack(app.track, mix.TrackMSToFrames(app.track, 1000))
		time.sleep(1000 * time.Millisecond)
		mix.DestroyMixer(app.mixer)
		//sdl.CloseAudioDevice(app.audioDevice)
	}
	mix.Quit()

	sdl.Log(fmt.ctprintfln("Application quit with result: {}", result))
	sdl.Quit()
}

update_depth_texture :: proc(app: ^AppContext) -> (ok: bool) {
	width  := app.pixel_size.x
	height := app.pixel_size.y

	// A minimized window can have a zero-sized drawable surface.
	if width <= 0 || height <= 0 {
		if app.depth_texture != nil {
			sdl.ReleaseGPUTexture(app.gpu, app.depth_texture)
			app.depth_texture = nil
			sdl.Log(fmt.ctprintf("Released depth texture: (%v)", app.depth_format))
		}
		return true
	}

	// Replace the existing depth texture.
	if app.depth_texture != nil {
		sdl.ReleaseGPUTexture(app.gpu, app.depth_texture)
		app.depth_texture = nil
	}

	create_info := sdl.GPUTextureCreateInfo{
		type = .D2,
		format = app.depth_format,
		usage = {.DEPTH_STENCIL_TARGET},
		width = u32(width),
		height = u32(height),
		layer_count_or_depth = 1,
		num_levels = 1,
		sample_count = ._1,
		props = 0,
	}

	app.depth_texture = sdl.CreateGPUTexture(app.gpu, create_info)
	if app.depth_texture == nil {
		sdl.Log(fmt.ctprintf("Failed to create depth texture %dx%d: %s", width, height, sdl.GetError()))
		return false
	}
	sdl.Log(fmt.ctprintf("Created depth texture: %dx%d (%v)", width, height, app.depth_format))

	return true
}


support_log :: proc(message: cstring, supported: bool) {
	sdl.Log("[%s] %s", cstring(supported ? " YES " : "  NO "), message)
}
