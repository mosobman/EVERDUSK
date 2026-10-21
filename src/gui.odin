package main

import "core:fmt"
import "core:math/linalg"
import "core:math/linalg/hlsl"
import im "shared:imgui"
import "shared:imgui/imgui_impl_sdl3"
import "shared:imgui/imgui_impl_sdlgpu3"
import mix "vendor:sdl3/mixer"
import cbt "cbt"
import cam "camera"

io: ^im.IO

gui_setup :: proc(app: ^AppContext) {
	im.CHECKVERSION()
	ensure(im.CreateContext()!=nil, "Failed to create ImGui Context")
	io = im.GetIO()
	io.ConfigFlags += {.NavEnableKeyboard, .NavEnableGamepad}
	io.IniFilename = "config.ini"

	im.StyleColorsDark()
	style := im.GetStyle()
	style.WindowRounding = 0
	style.Colors[im.Col.WindowBg].w /= 2.0
	
	ensure(imgui_impl_sdl3.InitForSDLGPU(app.window), "Failed to initialise ImGui: SDL3(SDL_gpu")
	ensure(imgui_impl_sdlgpu3.Init({
		Device=app.gpu,
		ColorTargetFormat=app.swapchain_format,
		MSAASamples=._1,
		SwapchainComposition=.SDR, // Only used in multi-viewports mode.
		PresentMode=.VSYNC,        // Only used in multi-viewports mode.
	}), "Failed to initialise ImGui: SDL3_GPU")
}
gui_cleanup :: proc() {
	imgui_impl_sdlgpu3.Shutdown()
	imgui_impl_sdl3.Shutdown()
	im.DestroyContext()
}

gui_render :: proc(app: ^AppContext) {
	imgui_impl_sdlgpu3.NewFrame()
	imgui_impl_sdl3.NewFrame()
	im.NewFrame()

	if !io.WantCaptureMouse && app.mouse_pos != OFFSCREEN {
		//old := screen_to_world(app.mouse_pos)
		//if app.mouse_scroll != 0 {
		//	camera.zoom *= hlsl.pow(1.1, app.mouse_scroll)
		//	camera.zoom = camera_zoom()
		//}
		//new := screen_to_world(app.mouse_pos)
		//camera.position.offset += old-new
		//if app.mouse_down {
		//	diff := app.mouse_rel / camera.zoom
		//	camera.position.offset += diff * {-1,-1}
		//}
	}
	if !io.WantCaptureKeyboard {
		//moveUnit := io.DeltaTime * 4.0 * (im.IsKeyDown(.LeftShift) ? 2.0 : 1.0)
		//if im.IsKeyDown(.A) do app.player.coord.offset.x -= moveUnit
		//if im.IsKeyDown(.D) do app.player.coord.offset.x += moveUnit
		//if im.IsKeyDown(.W) do app.player.coord.offset.y -= moveUnit
		//if im.IsKeyDown(.S) do app.player.coord.offset.y += moveUnit
	}
	
	if im.BeginMainMenuBar() {
		if im.BeginMenu("File") {
			if im.MenuItem("Exit", "Esc / Alt+F4") {
				app.app_quit = .SUCCESS
			}
			im.EndMenu()
		}
		im.EndMainMenuBar()
	}
	
	if im.Begin("Graphical Window", flags={.AlwaysAutoResize}) {
		im.Text("FPS: %.3f", io.Framerate); im.SameLine()
		im.SeparatorEx({.Vertical}); im.SameLine()
		im.Text("DeltaTime: %.2f ms", io.DeltaTime*1000.0)
		im.SeparatorText("Options")
		im.Checkbox("Wireframe", &app.wireframe)
		im.Checkbox("Flat-shading", &app.flatshading)
		previous_vsync := app.vsync_enabled
		if im.Checkbox("VSync", &app.vsync_enabled) && !set_vsync_enabled(app, app.vsync_enabled) {
			app.vsync_enabled = previous_vsync
		}
		im.Checkbox("FPS Cap", &app.fps_cap_enabled)
		if app.fps_cap_enabled {
			fps_target := i32(app.fps_target)
			if im.DragInt("FPS Target", &fps_target, 1.0, 1, 1000, flags={.ClampOnInput}) {
				app.fps_target = u32(fps_target)
			}
		}
		gain := mix.GetMixerGain(app.mixer)
		if im.DragFloat("Music Volume", &gain, 0.001, 0.0, 2.0, flags={.ClampOnInput}) do _=mix.SetMixerGain(app.mixer, gain)
		im.SeparatorText("CBT")
		if cbt.ctx != nil {
			pause_key_pressed := im.IsKeyPressed(.P)
			if pause_key_pressed do app.cbt_paused = !app.cbt_paused
			if im.Checkbox("Pause refinement", &app.cbt_paused) || pause_key_pressed {
				cbt.set_worker_paused(cbt.ctx, app.cbt_paused)
			}
			stats := cbt.get_worker_stats(cbt.ctx)
			im.Text("Debug mode: %s", cbt_mode_name(stats.mode))
			if im.Button("Cycle debug mode") {
				cycle_cbt_mode(&stats.mode)
				cbt.set_worker_mode(cbt.ctx, stats.mode)
			}
			im.Text("Vertices: %d / %d", int(stats.vertex_count), len(app.graphics.vertices.data))
			im.Text("Triangles: %d / %d", int(stats.triangle_count), len(app.graphics.indices.data)/3)
			im.Text("Operations: %d", int(stats.operation_count))
			im.Text(fmt.ctprintf("Transfer Buffer Size: %M", transfer.size))
			radius_changed := im.DragFloat("Radius", &app.cbt_radius)
			split_changed := im.DragFloat("Split Edge (px)", &app.cbt_split_edge)
			seed_changed := im_DragInt64("Seed", &app.cbt_seed)
			if radius_changed || split_changed || seed_changed {
				cbt.request_worker_reset(cbt.ctx, app.cbt_radius, app.cbt_split_edge, app.cbt_seed)
			}
		}
		im.SeparatorText("Camera")
		im.Text("CBT LOD uses the render camera")
		speed := linalg.exp(app.graphics.cameraSpeed) * 0.01
		im.DragFloat3("Position", &app.graphics.camera.position, speed)
		im.DragFloat("Speed", &app.graphics.cameraSpeed, 0.01)
		yaw_deg := hlsl.degrees(app.graphics.camera.yaw)
		pitch_deg := hlsl.degrees(app.graphics.camera.pitch)
		roll_deg := hlsl.degrees(app.graphics.camera.roll)
		orientation_changed := im.DragFloat("Pitch", &pitch_deg, 0.5) ||
			im.DragFloat("Yaw", &yaw_deg, 0.5) ||
			im.DragFloat("Roll", &roll_deg, 0.5)
		if orientation_changed {
			cam.set_yaw_pitch_roll(
				&app.graphics.camera,
				hlsl.radians(yaw_deg),
				hlsl.radians(pitch_deg),
				hlsl.radians(roll_deg),
			)
		}
		fov_deg := hlsl.degrees(app.graphics.camera.fov)
		if im.DragFloat("Fov(Y)", &fov_deg, 0.1, 10.0, 170.0, flags={.ClampOnInput}) {
			app.graphics.camera.fov = hlsl.radians(fov_deg)
		}
		im.DragFloat("Near", &app.graphics.camera.near, 0.0001, 0.0, 1.0, flags={.ClampOnInput})
		im.DragFloat("Far", &app.graphics.camera.far, 0.1, flags={.ClampOnInput})
		im.SeparatorText("Lighting")
		im.DragFloat3("Position#light", cast(^[3]f32)&app.graphics.cameraData.LightPosition, 0.5)
		im.ColorEdit3("Colour#light", cast(^[3]f32)&app.graphics.cameraData.LightColour, flags={.Float})
		im.Separator()
		if im.Button("Press Me To Quit!") do app.app_quit = .SUCCESS
		im.Separator()
	}
	im.End()

	im.ShowDemoWindow()

	im.Render()
}

cbt_mode_name :: proc(mode: cbt.Mode) -> cstring {
	switch mode {
	case .None:     return "None"
	case .Thin:     return "Thin"
	case .Normal:   return "Normal"
	case .Longrays: return "Long rays"
	}
	return "Unknown"
}

cycle_cbt_mode :: proc(mode: ^cbt.Mode) {
	switch mode^ {
	case .None:     mode^ = .Thin
	case .Thin:     mode^ = .Normal
	case .Normal:   mode^ = .Longrays
	case .Longrays: mode^ = .None
	}
}

im_DragInt64 :: proc(label: cstring, v: ^i64, v_speed: f32 = 1.0, v_min: i32 = {}, v_max: i32 = {}, format: cstring = "%d", flags: im.SliderFlags = {}) -> (changed: bool) {
	value := i32(v^)
	changed = im.DragInt(label, &value, v_speed, v_min, v_max, format, flags)
	v^ = i64(value)
	return
}
im_DragUint8 :: proc(label: cstring, v: ^u8, v_speed: f32 = 1.0, v_min: i32 = {}, v_max: i32 = {}, format: cstring = "%d", flags: im.SliderFlags = {}) -> (changed: bool) {
	value := i32(v^)
	changed = im.DragInt(label, &value, v_speed, v_min, v_max, format, flags)
	v^ = u8(value)
	return
}
