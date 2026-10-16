package main

import "core:math/linalg"
import "core:time"
import im "shared:imgui"
import "shared:imgui/imgui_impl_sdl3"
import "shared:imgui/imgui_impl_sdlgpu3"
import mix "vendor:sdl3/mixer"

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
		im.BeginDisabled()
		seconds := f32(time.duration_seconds(time.tick_since(app.start)))
		im.DragFloat("Time (seconds)", &seconds)
		im.EndDisabled()
		im.Checkbox("Wireframe", &app.wireframe)
		gain := mix.GetMixerGain(app.mixer)
		if im.DragFloat("Music Volume", &gain, 0.001, 0.0, 2.0, flags={.ClampOnInput}) do _=mix.SetMixerGain(app.mixer, gain)
		im.SeparatorText("Camera")
		im.DragFloat3("Position", cast(^[3]f32)&app.graphics.cameraData.CameraPosition, 0.01)
		im.DragFloat("Speed", &app.graphics.cameraSpeed, 0.01)
		im.DragFloat("Pitch", &app.graphics.cameraPitch, 0.5, -90, +90)
		app.graphics.cameraPitch = linalg.clamp(app.graphics.cameraPitch, -89.99, +89.99)
		im.DragFloat("Yaw", &app.graphics.cameraYaw, 0.5)
		app.graphics.cameraYaw = linalg.mod(app.graphics.cameraYaw, 360.0)
		im.DragFloat("Fov(Y)", &app.graphics.cameraFovy, 0.1, 10.0, 170.0, flags={.ClampOnInput})
		im.DragFloat("Near", &app.graphics.cameraNear, 0.0001, 0.0, 1.0, flags={.ClampOnInput})
		im.DragFloat("Far", &app.graphics.cameraFar, 0.1, flags={.ClampOnInput})
		im.SeparatorText("Lighting")
		im.DragFloat3("Position#light", cast(^[3]f32)&app.graphics.cameraData.LightPosition, 0.5)
		im.ColorEdit3("Colour#light", cast(^[3]f32)&app.graphics.cameraData.LightColour)
		im.Separator()
		if im.Button("Press Me To Quit!") do app.app_quit = .SUCCESS
		im.Separator()
	}
	im.End()

	im.Render()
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
