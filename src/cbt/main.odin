package cbt

/*
===TODO===
Attempt running it in fake parallel using a thread pool
*/

import sdl "vendor:sdl3"
import "core:math/linalg"
import "core:fmt"
import "core:c"


ctx: ^Context
init_context :: proc() {
	reset_context()
	
	a := u32(tree_insert(&ctx.vertices, random_vert(WIDTH/2.0 - HEIGHT/2.0 + 10, 10       , 0)))
	b := u32(tree_insert(&ctx.vertices, random_vert(WIDTH/2.0 - HEIGHT/2.0 + 10, HEIGHT-10, 0)))
	c := u32(tree_insert(&ctx.vertices, random_vert(WIDTH/2.0 + HEIGHT/2.0 - 10, HEIGHT-10, 0)))
	d := u32(tree_insert(&ctx.vertices, random_vert(WIDTH/2.0 + HEIGHT/2.0 - 10, 10       , 0)))
	
	tree_insert(&ctx.triangles, Triangle{b, a, c,  1, -1, -1, 0, 0})
	tree_insert(&ctx.triangles, Triangle{d, c, a,  0, -1, -1, 1, 0})
}
step_context :: proc() {
	if ctx.paused do return
	//init_context()
	for _ in 0..<1 {
		create_and_resolve_operations()
	}
}


main :: proc() {
	//sumreduction_test();

	meta_ok := sdl.SetAppMetadata("SDL CBT", "0.1", "net.mos.cbt")

	// Initialize SDL
	sdl_ok := sdl.Init({.VIDEO})
	defer sdl.Quit()

	if !meta_ok || !sdl_ok {
		fmt.panicf("Failed to initialize: {}", sdl.GetError())
	}

	// set driver based on priority per OS type
	driver := load_and_set_driver()

	window   := sdl.CreateWindow("CBT Renderer", WIDTH, HEIGHT, {.RESIZABLE})
	renderer := sdl.CreateRenderer(window, driver)
	sdl.SetRenderLogicalPresentation(renderer, WIDTH, HEIGHT, .LETTERBOX)
	sdl.SetWindowSize(window, 1600, 900)
	x,y :c.int= 0,0
	sdl.GetWindowPosition(window, &x,&y)
	x -= (1600-WIDTH)/2
	y -= (900-HEIGHT)/2
	sdl.SetWindowPosition(window,  x, y)
	sdl.SetRenderDrawBlendMode(renderer, {.BLEND})

	defer sdl.DestroyWindow(window)
	defer sdl.DestroyRenderer(renderer)

	// Enable VSync
	vsync_ok := sdl.SetRenderVSync(renderer, 1)
	if !vsync_ok {
		fmt.eprintln("Failed to enable VSync")
	}

	// Some variables for main loop
	display_id      := sdl.GetDisplayForWindow(window)
	display_mode    := sdl.GetCurrentDisplayMode(display_id)
	refresh_rate    := display_mode.refresh_rate
	vsync_enabled   := true
	fps_cap_enabled := true
	fps_target      := 120
	fps: f64         = 1.0
	frames          := 0
	time            := 0.0

	ctx = new(Context)
	//ctx.wireframe = true; ctx.mode = .Longrays
	make_context(levels=10)
	init_context()
	color: sdl.FColor

	// some data for printing debug info
	drivers, _ := get_driver_names()
	defer delete(drivers)

	controls := [][]cstring {
		{"Quit",           "ESC", ""},
		{"Toggle Vsync",   "V", ""},
		{"Toggle FPS Cap", "F", ""},
		{"Toggle Mesh",    "M", ""},
		{"Long Rays",      "L", ""},
		{"Toggle Refine",  "P", ""},
		{"Frustum Move",   "WASD", ""},
		{"Frustum Near",   "R-", "T+"},
		{"Frustum Far",    "G-", "H+"},
	}

	// Main loop
	main_loop: for {

		// Get counter before whole frame
		frame_start := sdl.GetTicksNS()
		frames += 1
		if frames%1 == 0 do step_context()

		if !ctx.paused {
			move_frustum(&frustum, f32(time), Vec2{WIDTH/5.0, HEIGHT/5.0}, Vec2{1, 2})
			frustum.position += {WIDTH/2.0, HEIGHT/2.0}
			frustum.yaw += 5.0 * f32(1.0/fps)
		}
		// Handle events
		for e: sdl.Event; sdl.PollEvent(&e); {
			#partial switch e.type {
			case .QUIT:
				break main_loop
			case .WINDOW_CLOSE_REQUESTED:
				break main_loop
			case .KEY_DOWN:
				switch e.key.key {
				case sdl.K_W: frustum.position.y -= (200.0/f32(fps)) / camera.zoom
				case sdl.K_A: frustum.position.x -= (200.0/f32(fps)) / camera.zoom
				case sdl.K_S: frustum.position.y += (200.0/f32(fps)) / camera.zoom
				case sdl.K_D: frustum.position.x += (200.0/f32(fps)) / camera.zoom
				case sdl.K_Q: frustum.yaw -= linalg.PI/f32(fps) / camera.zoom
				case sdl.K_E: frustum.yaw += linalg.PI/f32(fps) / camera.zoom
				case sdl.K_R: frustum.near -= (200.0/f32(fps)) / camera.zoom
				case sdl.K_T: frustum.near += (200.0/f32(fps)) / camera.zoom
				case sdl.K_G: frustum.far -= (200.0/f32(fps)) / camera.zoom
				case sdl.K_H: frustum.far += (200.0/f32(fps)) / camera.zoom
				}
			case .KEY_UP:
				switch e.key.key {
				case sdl.K_ESCAPE:
					break main_loop
				case sdl.K_V:
					vsync_enabled = !vsync_enabled
					sdl.SetRenderVSync(renderer, vsync_enabled ? 1 : sdl.RENDERER_VSYNC_DISABLED)
				case sdl.K_F:
					fps_cap_enabled = !fps_cap_enabled
				case sdl.K_M:
					ctx.wireframe = !ctx.wireframe
				case sdl.K_L:
					switch ctx.mode {
					case .None: ctx.mode = .Thin
					case .Thin: ctx.mode = .Normal
					case .Normal: ctx.mode = .Longrays
					case .Longrays: ctx.mode = .None
					}
				case sdl.K_P:
					ctx.paused = !ctx.paused
				}
			case .MOUSE_BUTTON_DOWN:
				if e.button.button == sdl.BUTTON_LEFT {
					dragging = true
				}
			case .MOUSE_BUTTON_UP:
				if e.button.button == sdl.BUTTON_LEFT {
					dragging = false
				}
			case .MOUSE_MOTION:
				if dragging {
					delta := Vec2{e.motion.xrel, e.motion.yrel}
					camera.offset += delta / camera.zoom
				}
			case .MOUSE_WHEEL:
				zoom_factor := f32(1.1)

				if e.wheel.y > 0 {
					camera.zoom *= zoom_factor
				}
				if e.wheel.y < 0 {
					camera.zoom /= zoom_factor
				}
				camera.zoom = max(camera.zoom, 0.05) //, 100_000.0)
			}
		}

		//now    := f64(frame_start) / 1000000000.000 // convert to seconds
		color.r = f32(0.15)
		color.g = f32(0.15)
		color.b = f32(0.15)
		color.a = sdl.ALPHA_OPAQUE_FLOAT // opaque

		// Set new background color
		sdl.SetRenderDrawColorFloat(renderer, color.r, color.g, color.b, color.a)
		sdl.RenderClear(renderer)

		// Set color compliment of background and draw triangle(s)
		sdl.SetRenderDrawColor(renderer, 255, 255, 255, 100)
		render(renderer, ctx)

		// Set font color and some debug text
		r: f32 // mini row iterator
		row :: proc(row: ^f32, height: f32) -> f32 { row^ += height; return row^ }
		sdl.SetRenderDrawColor(renderer, 255, 255, 255, 255)
		sdl.RenderDebugText(renderer, 10, row(&r, 10), "Concurrent Binary Tree!"); row(&r,25)
		sdl.RenderDebugText(renderer, 10, row(&r, 15), fmt.ctprintf("%s({},{})", "Vertex Tree", len(ctx.vertices.levels), typeid_of(sdl.Vertex)))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s (%.2f%%) %v/%v", "Vertex Count:", 100.0*f32(ctx.vertices.levels[0].slots[0])/f32(ctx.vertices.levels[0].cap), ctx.vertices.levels[0].slots[0], ctx.vertices.levels[0].cap))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s%M", "  Memory:", tree_footprint(&ctx.vertices)))
		sdl.RenderDebugText(renderer, 10, row(&r, 15), fmt.ctprintf("%s({},{})", "Triangle Tree", len(ctx.triangles.levels), typeid_of(Triangle)))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s (%.2f%%) %v/%v", "Triangle Count:", 100.0*f32(ctx.triangles.levels[0].slots[0])/f32(ctx.triangles.levels[0].cap), ctx.triangles.levels[0].slots[0], ctx.triangles.levels[0].cap))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s%M", "  Memory:", tree_footprint(&ctx.triangles)))
		sdl.RenderDebugText(renderer, 10, row(&r, 15), fmt.ctprintf("%-16s%v", "Operation Count:", len(ctx.operations)))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s%M", "  Memory:", 30*len(ctx.operations)))
		sdl.RenderDebugText(renderer, 10, row(&r, 35), fmt.ctprintf("%-16s%v", "VSync Enabled:", vsync_enabled))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s%v Hz", "  Refresh Rate:", refresh_rate))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s%v", "FPS Capped:", fps_cap_enabled))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s%i", "FPS Target:", fps_target))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s%.2f", "FPS Current:", fps))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("%-16s%.3f ms", "Frame Time:", 1000.0/fps))
		sdl.RenderDebugText(renderer, 10, row(&r, 20), "Found Drivers:")
		for d in drivers {
			sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("  %s %s", d, d == driver ? "(Loaded)":""))
		}
		sdl.RenderDebugText(renderer, 10, row(&r, 20), "Controls:")
		for c in controls {
			sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("  %-16s%-2s%s", c[0], c[1], c[2]))
		}
		sdl.RenderDebugText(renderer, 10, row(&r, 30),  fmt.ctprint("Camera{"))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("  offset = %v", camera.offset))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("  zoom   = %v", camera.zoom))
		sdl.RenderDebugText(renderer, 10, row(&r, 10),  fmt.ctprint("}"))
		sdl.RenderDebugText(renderer, 10, row(&r, 20),  fmt.ctprint("Frustum{"))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("  position     = %v", frustum.position))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("  fov,near,far = %.2f, %.2f, %.2f", frustum.fov, frustum.near, frustum.far))
		sdl.RenderDebugText(renderer, 10, row(&r, 10), fmt.ctprintf("  yaw          = %.2f", frustum.yaw))
		sdl.RenderDebugText(renderer, 10, row(&r, 10),  fmt.ctprint("}"))

		// free context.temp_allocator from use of fmt.ctprint
		free_all(context.temp_allocator)

		// Present renderer
		sdl.RenderPresent(renderer)

		// Get counter after whole frame
		frame_end := sdl.GetTicksNS()

		// Cap fps if enabled
		npf_target := u64(1000000000 / fps_target) // nanoseconds per frame target
		if fps_cap_enabled && (frame_end - frame_start) < npf_target {
			sleep_time := npf_target - (frame_end - frame_start)
			sdl.DelayPrecise(sleep_time)
			frame_end = sdl.GetTicksNS() // Update frame_end counter to include sleep_time for fps calculation
		}

		// update fps tracker
		fps = 1000000000.000 / f64(frame_end - frame_start)
		time += 1.0/fps
	}
	
	display_tree(&ctx.vertices)
	display_tree(&ctx.triangles)
}
