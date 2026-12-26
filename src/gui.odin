package main

import "core:fmt"
import "core:math/linalg"
import "core:math/linalg/hlsl"
import im "shared:imgui"
import "shared:imgui/imgui_impl_sdl3"
import "shared:imgui/imgui_impl_sdlgpu3"
import sdl "vendor:sdl3"
import mix "vendor:sdl3/mixer"
import cbt "cbt"
import utils "utils"
import hk "height"

io: ^im.IO

gui_setup :: proc(app: ^AppContext) {
	im.CHECKVERSION()
	ensure(im.CreateContext()!=nil, "Failed to create ImGui Context")
	io = im.GetIO()
	io.ConfigFlags += {.NavEnableKeyboard, .NavEnableGamepad}
	io.IniFilename = utils.get_pref_path_cstring("config.ini")
	sdl.Log("Set ImGui::IniFilename: %s", io.IniFilename)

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

	im.SetNextWindowPos({f32(app.pixel_size.x)-256-48, 32})
	if im.Begin(TITLE, flags={.AlwaysAutoResize}) {
		im.Text(TITLE)
		im.SameLine(); im.SeparatorEx({.Vertical}); im.SameLine()
		im.Text(VERSION)
		im.SameLine(); im.SeparatorEx({.Vertical}); im.SameLine()
		im.Text(IDENTIFIER)
		im.Separator()
		im.Image(app.icon.ref, ([2]f32)(app.icon.size))
		im.Separator()
		if im.Button("Press Me To Quit!") do app.app_quit = .SUCCESS
		im.SameLine()
		if im.Button("Launch Node Editor") do app.cbt_context.try_launch = true
	}
	im.End()
	im.SetNextWindowPos({32, 32})
	if im.Begin("Graphical Window", flags={.AlwaysAutoResize}) {
		im.Text("FPS: %.3f", io.Framerate); im.SameLine()
		im.SeparatorEx({.Vertical}); im.SameLine()
		im.Text("DeltaTime: %.2f ms", io.DeltaTime*1000.0)
		im.SeparatorText("Options")
		im.Checkbox("Wireframe", &app.wireframe)
		im.SameLine()
		im.Checkbox("Flat-shading", &app.flatshading)
		previous_vsync := app.vsync_enabled
		if im.Checkbox("VSync", &app.vsync_enabled) && !set_vsync_enabled(app, app.vsync_enabled) {
			app.vsync_enabled = previous_vsync
		}
		im.SameLine()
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
			if im.Checkbox("City surface height colours", &app.city_surface_coloring) {
				cbt.set_worker_city_surface_coloring(cbt.ctx, app.city_surface_coloring)
			}
			if app.city_surface_coloring do im.Text("DSM offset: ground, 3 m yellow, 12 m orange, 30 m+ magenta")
			pause_key_pressed := im.IsKeyPressed(.P)
			if pause_key_pressed do app.cbt_paused = !app.cbt_paused
			if im.Checkbox("Pause refinement", &app.cbt_paused) || pause_key_pressed {
				cbt.set_worker_paused(cbt.ctx, app.cbt_paused)
			}
			stats := cbt.get_worker_stats(cbt.ctx)
			im.Text("Debug mode: %s", cbt_mode_name(stats.mode))
			im.SameLine()
			if im.Button("Cycle debug mode") {
				cycle_cbt_mode(&stats.mode)
				cbt.set_worker_mode(cbt.ctx, stats.mode)
			}
			im.Text("Vertices: %d / %d", int(stats.vertex_count), len(app.graphics.vertices.data))
			im.Text("Triangles: %d / %d", int(stats.triangle_count), len(app.graphics.indices.data)/3)
			im.Text("Operations: %d", int(stats.operation_count))
			im.Text(fmt.ctprintf("Transfer Buffer Size: %M", transfer.size))
			radius_changed := im.DragFloat("Radius", &app.cbt_radius)
			split_changed := im.DragFloat("Split Edge (px)", &app.cbt_split_edge, 0.05)
			seed_changed := im_DragInt64("Seed", &app.cbt_seed)
			if radius_changed || split_changed || seed_changed {
				cbt.request_worker_reset(cbt.ctx, app.cbt_radius, app.cbt_split_edge, app.cbt_seed)
			}
		}
		im.SeparatorText("Camera")
		im.Text("CBT LOD uses the render camera")
		speed := linalg.exp(app.graphics.cameraSpeed) * 0.01
		im.DragFloat3("Position", &app.graphics.camera.position, speed)
		{
			latlong: [2]f32
			latlong.x, latlong.y = hk.latlong(app.graphics.camera.position)
			latlong = linalg.to_degrees(latlong)
			alt := linalg.length(app.graphics.camera.position) - app.cbt_radius
			if im.DragFloat2("Lat/Long", &latlong, 0.5) ||
				im.DragFloat("Altitude", &alt, 5.0) {
				latlong = linalg.to_radians(latlong)
				p := hk.latlong_to_3d(latlong.x, latlong.y)
				p *= app.cbt_radius + alt
				app.graphics.camera.position = p
			}
			
			Location :: struct {
				name: cstring,
				latlongalt: [3]f32,
			}
			items := []Location{
				{"England", {52.908,-2.306,978}},
				{"City University", {51.5272,-0.10225,978}},
				{"Scotland", {56.490, -4.202, 1345}},
				{"Wales", {52.130, -3.783, 1085}},
				{"Northern Ireland", {54.787, -6.492, 850}},
				{"Ireland", {53.412, -8.243, 1038}},
				{"France", {46.227, 2.213, 4807}},
				{"United States", {37.090, -95.712, 6190}},
				// --- Mountain Chains & High-Contrast Topography ---
				{"Swiss Alps (Matterhorn)", {45.976, 7.658, 4478}},      // Distinct isolated spike
				{"Japanese Alps (Mt Fuji)", {35.360, 138.727, 3776}},    // Massively prominent solitary peak
				{"Himalayas (Mt Everest)", {27.988, 86.925, 8848}},     // Huge signature blob at 5km scale
				{"Andes (Aconcagua)", {-32.653, -70.010, 6961}},         // Dominant South American peak
				{"Rockies (Denali)", {63.069, -151.006, 6190}},          // Highest peak in North America
				{"Kilimanjaro", {-3.067, 37.355, 5895}},                // Massive isolated volcanic dome
				{"Teide (Tenerife Island)", {28.272, -16.642, 3715}},   // Ocean island spiking high out of water
				// --- Deep Depressions & Sinks ---
				{"Dead Sea Depression", {31.500, 35.500, -430}},        // Extreme low elevation drop
				{"Death Valley (Badwater)", {36.230, -116.826, -86}},    // Sharp, low-lying desert valley floor
				// --- Unique Geomorphic Formations ---
				{"Grand Canyon Rim", {36.054, -112.140, 2074}},         // High plateau dropping instantly into canyon
				{"Hawaiian Shield (Mauna Kea)", {19.820, -155.468, 4207}}, // Rises over 4km directly from an island cluster
			}
			@(static) current_item_idx := i32(0)
			if im.BeginCombo("POIs", items[current_item_idx].name) {
				for item, idx in items {
					is_selected := (current_item_idx == i32(idx))
					if im.Selectable(item.name, is_selected) do current_item_idx = i32(idx)
					if is_selected do im.SetItemDefaultFocus()
				}
				im.EndCombo()
			}
			
			im.SameLine()
			
			if im.Button("Go To") {
				item := items[current_item_idx]
				sdl.Log("Hello from %s!!!", item.name)
				latlong = linalg.to_radians(item.latlongalt.xy)
				p := hk.latlong_to_3d(latlong.x, latlong.y)
				p *= app.cbt_radius + item.latlongalt.z + 300000.0
				app.graphics.camera.position = p
			}
		}
		im.DragFloat("Speed", &app.graphics.cameraSpeed, 0.01)
		im.Text("Free flight: mouse look, Q/E roll, WASD + Space/Shift move")
		im.Text("Camera orientation is quaternion-based")
		orientation := fmt.ctprintf("%v", app.graphics.camera.orientation)
		if im.Button(orientation) {
			sdl.SetClipboardText(orientation)
		}
		fov_deg := hlsl.degrees(app.graphics.camera.fov)
		if im.DragFloat("Fov(Y)", &fov_deg, 0.1, 10.0, 170.0, flags={.ClampOnInput}) {
			app.graphics.camera.fov = hlsl.radians(fov_deg)
		}
		im.DragFloat("Near", &app.graphics.camera.near, 0.0001, 0.0, 1.0, flags={.ClampOnInput})
		im.Checkbox("Auto Speed", &app.graphics.camera.auto_speed)
		im.SameLine()
		im.Checkbox("Auto Rotation", &app.graphics.camera.auto_rot)
		im.SameLine()
		im.Checkbox("Flight", &app.graphics.camera.flight)
		
		im.SeparatorText("Lighting")
		im.DragFloat3("Position#light", cast(^[3]f32)&app.graphics.cameraData.LightPosition, 0.5)
		im.ColorEdit3("Colour#light", cast(^[3]f32)&app.graphics.cameraData.LightColour, flags={.Float, .HDR})
		im.Separator()
	}
	im.End()

	//im.ShowDemoWindow()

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
