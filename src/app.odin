package main

import "core:math/linalg"
import "core:math/linalg/hlsl"
import "core:fmt"
import "core:time"
import sdl "vendor:sdl3"
import mix "vendor:sdl3/mixer"
import img "vendor:sdl3/image"
import cbt "cbt"
import im "shared:imgui"
import "shared:imgui/imgui_impl_sdl3"
import "shared:imgui/imgui_impl_sdlgpu3"
import cam "camera"
import utils "utils"

TITLE        :: "EVERDUSK"
ORGANISATION :: "SOBMAN"
VERSION      :: "0.1.0"
IDENTIFIER   :: "mos.odin.everdusk"
WIDTH  :: (HEIGHT*16)/9
HEIGHT :: 640
OFFSCREEN :: [2]f32{-999, -999}


AppContext :: struct {
	window: ^sdl.Window,
	size: [2]i32,
	pixel_size: [2]i32,
	audioDevice: sdl.AudioDeviceID,
	mixer: ^mix.Mixer,
	track: ^mix.Track,
	app_quit: sdl.AppResult,
	icon: utils.Image,

	start: time.Tick,
	tick: time.Tick,

	mouse_down: bool,
	mouse_pos, mouse_rel: [2]f32,
	mouse_scroll: f32,
	finger_count: i32,
	captured: bool,

	gpu: ^sdl.GPUDevice,
	shader_format: sdl.GPUShaderFormatFlag,
	swapchain_format: sdl.GPUTextureFormat,
	depth_format: sdl.GPUTextureFormat,
	present_mode: sdl.GPUPresentMode,
	vsync_enabled: bool,
	fps_cap_enabled: bool,
	fps_target: u32,

	wireframe, flatshading, city_surface_coloring: bool,
	cbt_context: cbt.Context,
	cbt_initialized: bool,
	cbt_paused: bool,
	cbt_radius, cbt_split_edge: f32,
	cbt_seed: i64,

	graphics: GraphicsStruct,
}


app_init :: proc(appstate: ^^AppContext, argc: i32, argv: [^]cstring) -> sdl.AppResult {
	// Setup the Application data
	app := new(AppContext)
	appstate^ = app
	app^ = {
		app_quit = .CONTINUE,
		size = {WIDTH, HEIGHT},
		start = time.tick_now(),
		present_mode = .IMMEDIATE,
		fps_target = 120,
		cbt_radius = cbt.RAD,
		cbt_split_edge = cbt.SPLIT_EDGE_PIXELS,
		cbt_paused = false,
		flatshading = true,
		city_surface_coloring = true,
	}
	app.tick = app.start
	// Initialisation
	_=sdl.SetAppMetadata(TITLE, VERSION, IDENTIFIER)
	if !sdl.Init({.VIDEO, .AUDIO}) do return Fail("Failed to initialise SDL3")
	sdl.Log("Initialised SDL3")
	if !mix.Init() do return Fail("Failed to initialise SDL3_mixer")
	sdl.Log("Initialised SDL3_mixer")
	when ODIN_DEBUG do sdl.LogWarn(0, "Current application was built with DEBUG tags!")
	buf: [128]u8
	copy_from_string(buf[:], ODIN_ARCH_STRING)
	sdl.Log("CPU: %s", raw_data(buf[:]))
	copy_from_string(buf[:], ODIN_OS_STRING)
	sdl.Log("Operating System: %s", raw_data(buf[:]))
	optimisation, ok := fmt.enum_value_to_string(ODIN_OPTIMIZATION_MODE)
	copy_from_string(buf[:], ok ? optimisation : "UNKNOWN")
	sdl.Log("Optimisation: %s", raw_data(buf[:]))
	copy_from_string(buf[:], ODIN_MICROARCH_STRING)
	sdl.Log("Microarchitecture: %s", raw_data(buf[:]))
	copy_from_string(buf[:], ODIN_ENDIAN_STRING)
	sdl.Log("Endianness: %s", raw_data(buf[:]))

	// Create a GPU device
	driver := load_and_set_driver()
	sdl.Log("Selected GPU driver: %s", driver)
	app.gpu, ok = utils.create_gpu(driver)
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
	sdl.Log(fmt.ctprintf("Presentation mode selected: {}", app.present_mode))
	if !sdl.SetGPUSwapchainParameters(app.gpu, app.window, .SDR, app.present_mode) do sdl.Log("Failed to set swapchain parameters!")
	else do sdl.Log("Set swapchain parameters!")
	app.swapchain_format = sdl.GetGPUSwapchainTextureFormat(app.gpu, app.window)
	if app.swapchain_format == .INVALID do return Fail("Failed to get swapchain format")
	sdl.Log(fmt.ctprintf("Detected swapchain format: {}", app.swapchain_format))
	support_log("GPU Supports .D32_FLOAT depth format", sdl.GPUTextureSupportsFormat(app.gpu, .D32_FLOAT, .D2, {.DEPTH_STENCIL_TARGET}))
	support_log("GPU Supports .D24_UNORM depth format", sdl.GPUTextureSupportsFormat(app.gpu, .D24_UNORM, .D2, {.DEPTH_STENCIL_TARGET}))
	support_log("GPU Supports .D16_UNORM depth format", sdl.GPUTextureSupportsFormat(app.gpu, .D16_UNORM, .D2, {.DEPTH_STENCIL_TARGET}))
	app.depth_format, ok = utils.choose_depth_format(app.gpu)
	if app.depth_format == .INVALID || !ok do return Fail("GPU does not support required D32_FLOAT depth target")
	sdl.Log(fmt.ctprintf("Selected depth format: {}", app.depth_format))
	
	gui_setup(app)

	appIcon := img.Load(utils.get_base_path_cstring("AppIcon.png"))
	sdl.SetWindowIcon(app.window, appIcon)

	// initialise SDL Mixer
	app.audioDevice = sdl.AUDIO_DEVICE_DEFAULT_PLAYBACK
	app.mixer = mix.CreateMixerDevice(app.audioDevice, nil)
	if app.mixer == nil do return Fail("Failed to create mixer device")

	app.track = mix.CreateTrack(app.mixer)

	// Load the music
	music := mix.LoadAudio(app.mixer, utils.get_base_path_cstring("astroneer-main-menu.mp3"), false)
	if music == nil do return Fail("Failed to load audio")

	// Play the music
	if !mix.SetTrackAudio(app.track, music) do return Fail("Failed to set track audio")
	if !mix.PlayTrack(app.track, 0) do return Fail("Failed to play track")
	if !mix.SetTrackLoops(app.track, -1) do return Fail("Failed to set track loops")
	if !mix.SetMixerGain(app.mixer, 0.4) do sdl.Log("Failed to mute music")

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
	sdl.Log("Finished Depth Texture")
	
	if sdl.SetGPUAllowedFramesInFlight(app.gpu, 1) do sdl.Log("Set GPU Allowed Frames In Flight: 1")
	else do sdl.Log("Failed to set GPU Allowed Frames In Flight to: 1")
	
	sdl.Log("Application started successfully!")

	app.icon, ok = utils.load_image(app.gpu, "AppIcon.png")
	if !ok do return Fail("Failed to load GPU texture: 'AppIcon.png'")

	cbt.ctx = &app.cbt_context
	cbt.make_context(levels=16)
	app.cbt_initialized = true
	cbt.init_context()
	if !graphics_init(app) do return Fail("Failed to initialize graphics buffers")
	graphics_update_camera(app, f32(app.pixel_size.x) / f32(app.pixel_size.y))
	graphics_update_cbt_camera(app)
	cbt.set_worker_paused(cbt.ctx, app.cbt_paused)
	if !cbt.start_worker(cbt.ctx) do return Fail("Failed to start CBT worker")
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
		switch event.key.key {
		case sdl.K_ESCAPE: {
			if app.captured {
				app.captured = false
				_=sdl.SetWindowRelativeMouseMode(app.window, false)
			} else {
				nevent := sdl.Event{ type = .QUIT }
				_=sdl.PushEvent(&nevent)
			}
		}
		}
	}
	case .KEY_DOWN: {
		switch event.key.key {
		case sdl.K_M: {
			app.wireframe = !app.wireframe
		}
		}
	}
	case .WINDOW_RESIZED: {
		sdl.GetWindowSize(app.window, &app.size.x, &app.size.y)
		sdl.GetWindowSizeInPixels(app.window, &app.pixel_size.x, &app.pixel_size.y)
		if !graphics_update_scene_targets(app) do app.app_quit = .FAILURE
	}
	case .MOUSE_BUTTON_DOWN: {
		if event.button.button == sdl.BUTTON_LEFT {
			app.mouse_down = true
			if !io.WantCaptureMouse && !app.captured {
				_=sdl.SetWindowRelativeMouseMode(app.window, true)
				app.captured = true
				app.mouse_rel = {0.0, 0.0}
			}
		}
	}
	case .MOUSE_BUTTON_UP: {
		if event.button.button == sdl.BUTTON_LEFT {
			app.mouse_down = false
		}
	}
	case .MOUSE_MOTION: {
		app.mouse_rel += {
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
		app.mouse_rel += [2]f32{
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
	frame_start := sdl.GetTicksNS()
	// Calculate a background color
	//dt := time.duration_seconds(time.tick_since(app.tick))
	//pdt := f32(min(1.0/60.0, dt))
	app.tick = time.tick_now()
	//times := f64(sdl.GetTicks()) / 1000.0

	if app.captured {
		gfx := &app.graphics
		moving := [3]f32{
			f32(im.IsKeyDown(.D)?1:0) - f32(im.IsKeyDown(.A)?1:0),
			f32(im.IsKeyDown(.Space)?1:0) - f32(im.IsKeyDown(.LeftShift)?1:0),
			f32(im.IsKeyDown(.S)?1:0) - f32(im.IsKeyDown(.W)?1:0),
		}
		yaw_delta := hlsl.radians(app.mouse_rel.x / 5.0)
		pitch_delta := -hlsl.radians(app.mouse_rel.y / 5.0)
		roll_delta := (f32(im.IsKeyDown(.E)?1:0) - f32(im.IsKeyDown(.Q)?1:0)) * io.DeltaTime * 1.5
		if gfx.camera.flight {
			pitch_delta += moving.z * io.DeltaTime * 1.5
			yaw_delta += moving.x * io.DeltaTime * 1.5
		}
		cam.rotate(&gfx.camera, yaw_delta, pitch_delta, roll_delta)
		cam.update(&gfx.camera)

		if im.IsKeyDown(.LeftCtrl) do gfx.cameraSpeed += io.DeltaTime * 2.0
		if im.IsKeyDown(.LeftAlt) do gfx.cameraSpeed -= io.DeltaTime * 2.0
		altitude :f32= app.cbt_context.origin_count == 0 ? 0.0 : 999_999_999.0
		nearest: [3]f32
		has_planet := app.cbt_context.origin_count > 0
		for planet in app.cbt_context.origins[:app.cbt_context.origin_count] {
			alt := max(0.0, hlsl.distance(planet.position, gfx.camera.position) - planet.radius)
			if (alt<altitude) {
				nearest = planet.position
			}
			altitude = min(altitude, alt)
		}
		speed := (hlsl.pow(gfx.cameraSpeed/14.0, 2.0)*4096.0) * clamp(altitude/5000.0, 1.0, 100_000.0)

		moveUnit := 4.0*hlsl.exp(gfx.cameraSpeed)
		if gfx.camera.auto_speed do moveUnit = speed

		if has_planet && gfx.camera.auto_rot {
			planet_normal := linalg.normalize(gfx.camera.position - nearest)
			target_right := linalg.normalize(linalg.cross(gfx.camera.forward, planet_normal))
			target_up := linalg.normalize(linalg.cross(target_right, gfx.camera.forward))
			target_q := linalg.quaternion_from_forward_and_up(gfx.camera.forward, target_up)
			gfx.camera.orientation = linalg.quaternion_slerp(gfx.camera.orientation, target_q, clamp(io.DeltaTime, 0.0, 1.0))
			gfx.camera.orientation = cam.normalize_orientation(gfx.camera.orientation)
		}

		movevec: [3]f32
		if gfx.camera.flight {
			movevec = {0,0,-1}
		} else {
			movevec = moving
		}
		move_direction := cam.local_to_world_direction(&gfx.camera, movevec)
		move_length := linalg.length(move_direction)
		if move_length > 1.0 do move_direction /= move_length
		gfx.camera.position += move_direction * moveUnit * io.DeltaTime
	}
	gui_render(app)
	draw_data := im.GetDrawData()
	

	// Camera Data
	graphics_update_sun(app)
	graphics_update_camera(app, f32(app.pixel_size.x) / f32(app.pixel_size.y))

	graphics_update_cbt_camera(app)
	if !graphics_copy_cbt_mesh(app) {
		sdl.Log("Failed to build CBT mesh")
		return .FAILURE
	}
	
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
				clear_color = auto_cast utils.rgb(0,0,0,255), // rgb(135, 206, 235, 255),
				load_op = .CLEAR,
				store_op = .STORE,
			}
			// Draw Here...
			if !graphics_render(app, cmdbuf, &colorTargetInfo) {
				sdl.Log("Failed to render CBT mesh")
				return .FAILURE
			}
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
	if app.fps_cap_enabled && app.fps_target > 0 {
		frame_target := u64(1_000_000_000) / u64(app.fps_target)
		frame_elapsed := sdl.GetTicksNS() - frame_start
		if frame_elapsed < frame_target do sdl.DelayPrecise(frame_target - frame_elapsed)
	}
	free_all(context.temp_allocator)
	app.mouse_rel = {0.0, 0.0}
	app.mouse_scroll = 0.0

	return app.app_quit
}

set_vsync_enabled :: proc(app: ^AppContext, enabled: bool) -> bool {
	mode := enabled ? sdl.GPUPresentMode.VSYNC : .IMMEDIATE
	if !sdl.SetGPUSwapchainParameters(app.gpu, app.window, .SDR, mode) {
		sdl.Log("Failed to change presentation mode: %s", sdl.GetError())
		return false
	}
	app.present_mode = mode
	app.vsync_enabled = enabled
	return true
}

app_quit :: proc(app: ^AppContext, result: sdl.AppResult) {
	sdl.Log("Quitting...")
	if app != nil {
		_=sdl.WaitForGPUIdle(app.gpu)
		gui_cleanup()
		graphics_quit(app)
		if app.cbt_initialized {
			cbt.destroy_context()
			cbt.ctx = nil
			app.cbt_initialized = false
		}
		sdl.ReleaseGPUTexture(app.gpu, app.icon.gpu)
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

support_log :: proc(message: cstring, supported: bool) {
	sdl.Log("[%s] %s", cstring(supported ? " YES " : "  NO "), message)
}
