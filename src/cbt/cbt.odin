package cbt

//import "core:sync"
import "core:math/linalg"
import "core:math/linalg/hlsl"
import "core:math/noise"
import "core:sync"
import "core:thread"
import "core:time"
import "core:fmt"
import cam "../camera"
import fn2 "../fn2"
import fn "shared:fast_noise"
import sdl "vendor:sdl3"
import hk "../height"

CBT_ITERATIONS   :: 4
CBT_MAXDEPTH     :: 54
CBT_ORIGIN_SHIFT :: 56
CBT_ORIGIN_MASK  :: u64(0xFF) << CBT_ORIGIN_SHIFT
CBT_PATH_MASK    :: (u64(1) << CBT_ORIGIN_SHIFT) - 1

cbt_origin :: proc(data: u64) -> u8 { return u8(data >> CBT_ORIGIN_SHIFT) }
cbt_path :: proc(data: u64) -> u64 { return data & CBT_PATH_MASK }

cbt_root_data :: proc(origin: u8, path: u64) -> u64 {
	return (u64(origin) << CBT_ORIGIN_SHIFT) | (path & CBT_PATH_MASK)
}

cbt_child_data :: proc(data: u64, suffix: u64, suffix_bits: u8) -> u64 {
	origin := data & CBT_ORIGIN_MASK
	path := ((data & CBT_PATH_MASK) << suffix_bits) | suffix
	return origin | (path & CBT_PATH_MASK)
}

cbt_parent_data :: proc(data: u64) -> u64 {
	return (data & CBT_ORIGIN_MASK) | ((data & CBT_PATH_MASK) >> 1)
}

make_context :: proc(levels: int) {
	ctx.vertices       = make_sumreduction_tree(Vertex,levels)
	ctx.vertices_made = true
	ctx.triangles      = make_sumreduction_tree(Triangle,levels)
	ctx.triangles_made = true
	ctx.operationsTree = make_sumreduction_tree(Operation,levels)
	ctx.operations = ctx.operationsTree.data
	ctx.mesh_vertices = make([]MeshVertex, len(ctx.vertices.data))
	ctx.mesh_indices  = make([]u32, len(ctx.triangles.data)*3)
	ctx.city_surface_coloring = true

	if ctx.terrain_noise.handle == nil {
		ctx.terrain_noise = fn2.new_node(fn.NewFromEncodedNodeTree(encodedNodeTree))
	}
	
	return
}
destroy_context :: proc() {
	stop_worker(ctx)
	if ctx.vertices_made  { destroy_sumreduction_tree(&ctx.vertices);  ctx.vertices_made  = false }
	if ctx.triangles_made { destroy_sumreduction_tree(&ctx.triangles); ctx.triangles_made = false }
	destroy_sumreduction_tree(&ctx.operationsTree)
	ctx.terrain_noise->destroy()
	delete(ctx.mesh_vertices)
	delete(ctx.mesh_indices)
	hk.destroy_earth_terrain(&ctx.terrain)
}
reset_context :: proc() {
	reset_sumreduction_tree(&ctx.vertices)
	reset_sumreduction_tree(&ctx.triangles)
	reset_sumreduction_tree(&ctx.operationsTree)
	ctx.origin_count = 0
	ctx.mesh_dirty = true
}

Context :: struct {
	vertices:   SumReductionTree(Vertex),
	triangles:  SumReductionTree(Triangle),
	operationsTree: SumReductionTree(Operation),
	operations: []Operation,
	mesh_vertices: []MeshVertex,
	mesh_indices: []u32,
	mesh_planets: [256]MeshPlanet,
	mesh_planet_count: u32,
	mesh_vertex_count, mesh_index_count: u32,
	mesh_ready: bool,
	mesh_dirty: bool,
	worker_thread: ^thread.Thread,
	worker_mutex: sync.Mutex,
	worker_stop: bool,
	worker_paused: bool,
	worker_camera: cam.Camera,
	worker_camera_current: cam.Camera,
	worker_camera_valid: bool,
	worker_stats: Worker_Stats,
	worker_error: bool,
	topology_update_id: u64,
	worker_requested_mode: Mode,
	worker_mode_changed: bool,
	worker_reset_requested: bool,
	worker_radius: f32,
	worker_split_edge: f32,
	worker_seed: i64,
	city_surface_coloring: bool,
	worker_city_surface_coloring: bool,
	worker_city_surface_color_changed: bool,
	vertex_allocation_indices: []u32,
	vertex_allocation_origins: []u8,
	vertex_allocation_count: int,
	vertex_allocation_written: int,
	vertex_noise_x, vertex_noise_y, vertex_noise_z: []f32,
	terrain_noise: fn2.Node,
	camera: ^cam.Camera,
	frustum: cam.Frustum,
	wireframe: bool,
	mode: Mode,
	seed: i64,
	vertices_made, triangles_made, paused: bool,
	origins: [256]Origin,
	origin_count: u16,
	ipcCtx:  ^fn.IpcCtx,
	recvBuf: [64 * 1024]u8, // Holds the encoded node tree.
	try_launch: bool,
	terrain: hk.Earth_Terrain,
}

MeshVertex :: struct #packed {
	position: hlsl.float3,
	normal: hlsl.float3,
	colour: hlsl.float4,
}

MeshPlanet :: struct #packed {
	position_radius: hlsl.float4,
}

Worker_Stats :: struct {
	vertex_count, triangle_count, operation_count: u32,
	mode: Mode,
}

// Apply terrain and surface displacement to vertices that existed before the worker starts.
// Newly split vertices are updated by apply_terrain_to_allocated_vertices().
apply_initial_terrain :: proc(ctx: ^Context) {
	if ctx == nil || len(ctx.terrain.regions) == 0 do return
	count := i32(ctx.vertices.levels[0].slots[0])
	if count == 0 do return

	for i in 0..<u32(count) {
		index := to_index(bin_to_slot(&ctx.vertices, i))
		vertex := &ctx.vertices.data[index]
		origin := ctx.origins[vertex.origin]
		direction := linalg.normalize(vertex.position-origin.position)
		terrain_m, surface_offset_m, _ := hk.sample_terrain(&ctx.terrain, direction)
		pivot := ctx.terrain.vertical_pivot_m
		height := pivot + (terrain_m-pivot)*ctx.terrain.terrain_vertical_exaggeration + surface_offset_m
		vertex.position = origin.position + direction*(origin.radius+height)
	}
}

start_worker :: proc(ctx: ^Context) -> bool {
	if ctx.worker_thread != nil do return true
	ctx.mesh_dirty = true
	ctx.worker_stop = false
	ctx.worker_thread = thread.create_and_start_with_data(rawptr(ctx), worker_main)
	return ctx.worker_thread != nil
}

stop_worker :: proc(ctx: ^Context) {
	if ctx == nil || ctx.worker_thread == nil do return
	//sync.mutex_lock(&ctx.worker_mutex)
	ctx.worker_stop = true
	//sync.mutex_unlock(&ctx.worker_mutex)
	thread.terminate(ctx.worker_thread, 0)
	ctx.worker_thread = nil
}

update_worker_camera :: proc(ctx: ^Context, camera: cam.Camera) {
	sync.mutex_lock(&ctx.worker_mutex)
	ctx.worker_camera = camera
	ctx.worker_camera_valid = true
	sync.mutex_unlock(&ctx.worker_mutex)
}

set_worker_paused :: proc(ctx: ^Context, paused: bool) {
	sync.mutex_lock(&ctx.worker_mutex)
	ctx.worker_paused = paused
	sync.mutex_unlock(&ctx.worker_mutex)
}

set_worker_mode :: proc(ctx: ^Context, mode: Mode) {
	sync.mutex_lock(&ctx.worker_mutex)
	ctx.worker_requested_mode = mode
	ctx.worker_mode_changed = true
	sync.mutex_unlock(&ctx.worker_mutex)
}

set_worker_city_surface_coloring :: proc(ctx: ^Context, enabled: bool) {
	sync.mutex_lock(&ctx.worker_mutex)
	ctx.worker_city_surface_coloring = enabled
	ctx.worker_city_surface_color_changed = true
	sync.mutex_unlock(&ctx.worker_mutex)
}

request_worker_reset :: proc(ctx: ^Context, radius, split_edge: f32, seed: i64) {
	sync.mutex_lock(&ctx.worker_mutex)
	ctx.worker_radius = radius
	ctx.worker_split_edge = split_edge
	ctx.worker_seed = seed
	ctx.worker_reset_requested = true
	sync.mutex_unlock(&ctx.worker_mutex)
}

get_worker_stats :: proc(ctx: ^Context) -> Worker_Stats {
	sync.mutex_lock(&ctx.worker_mutex)
	stats := ctx.worker_stats
	sync.mutex_unlock(&ctx.worker_mutex)
	return stats
}

worker_has_error :: proc(ctx: ^Context) -> bool {
	sync.mutex_lock(&ctx.worker_mutex)
	failed := ctx.worker_error
	sync.mutex_unlock(&ctx.worker_mutex)
	return failed
}

copy_ready_mesh :: proc(ctx: ^Context, vertices: []MeshVertex, indices: []u32, planets: []MeshPlanet) -> (vertex_count, index_count, planet_count: u32, copied: bool) {
	sync.mutex_lock(&ctx.worker_mutex)
	defer sync.mutex_unlock(&ctx.worker_mutex)
	if !ctx.mesh_ready do return
	if len(vertices) < int(ctx.mesh_vertex_count) || len(indices) < int(ctx.mesh_index_count) || len(planets) < int(ctx.mesh_planet_count) do return
	copy(vertices[:ctx.mesh_vertex_count], ctx.mesh_vertices[:ctx.mesh_vertex_count])
	copy(indices[:ctx.mesh_index_count], ctx.mesh_indices[:ctx.mesh_index_count])
	copy(planets[:ctx.mesh_planet_count], ctx.mesh_planets[:ctx.mesh_planet_count])
	vertex_count = ctx.mesh_vertex_count
	index_count = ctx.mesh_index_count
	planet_count = ctx.mesh_planet_count
	ctx.mesh_ready = false
	copied = true
	return
}

//encodedNodeTree :cstring= nil
//encodedNodeTree = "KQkVCSkJDQAO@BCQYAACR0SQwTAMDaxRsAgDtGBAIXCRcJKQAB@BCf8@AM@CC5qZGT8EAv8DAAQCKQkXCQ8AC@CkGAABQw0cECzMzMz8EAv8GAAQD@CBsAgLtFFAMAQJzGCwBAnEYTAFDDxhsAYGpGBA=="
//encodedNodeTree :: "KQkVCSkJDQAO@BCQYAACR0SgwTAMDaxRsAgDtGBAIXCR8CKQAB@BCf8BAAM@CG83MTD8ECwAAgEAEAikJFwkPAAg@BJBgAAUMNHBAszMzM/BAL/BgAEAw@CbAIC7RRQDAECcxgsAQJxGEwBQw8YbAGBqRgQ="
encodedNodeTree :: "KQkNAAg@BJBg@AHpFBAOamVk/C83MzD0EEwAAIMIb@AgQgQ="
worker_main :: proc(data: rawptr) {
	worker_ctx := (^Context)(data)
	worker_ctx.ipcCtx = fn.EditorIpcSetup(true)
	fn.EditorIpcSetNodeEditorPath(fn.NODE_EDITOR_PATH)
	if worker_ctx.ipcCtx == nil do sdl.Log("WARNING: FastNoise2 IPC setup failed!")
	for {
		msgType := fn.EditorIpcPollMessage(worker_ctx.ipcCtx, raw_data(worker_ctx.recvBuf[:]), size_of(worker_ctx.recvBuf))
		if (msgType == .SELECTED_NODE) {
			fn2.destroy_node(&worker_ctx.terrain_noise)
			worker_ctx.terrain_noise.handle = fn.NewFromEncodedNodeTree(cast(cstring)raw_data(worker_ctx.recvBuf[:]))
		}
		sync.mutex_lock(&worker_ctx.worker_mutex)
		try_launch := worker_ctx.try_launch
		if try_launch do worker_ctx.try_launch = false
		stop := worker_ctx.worker_stop
		paused := worker_ctx.worker_paused
		camera, camera_valid := worker_ctx.worker_camera, worker_ctx.worker_camera_valid
		reset := worker_ctx.worker_reset_requested
		mode_changed := worker_ctx.worker_mode_changed
		requested_mode := worker_ctx.worker_requested_mode
		city_surface_color_changed := worker_ctx.worker_city_surface_color_changed
		city_surface_coloring := worker_ctx.worker_city_surface_coloring
		radius, split_edge, seed := worker_ctx.worker_radius, worker_ctx.worker_split_edge, worker_ctx.worker_seed
		worker_ctx.worker_reset_requested = false
		worker_ctx.worker_mode_changed = false
		worker_ctx.worker_city_surface_color_changed = false
		sync.mutex_unlock(&worker_ctx.worker_mutex)
		if try_launch {
			if !fn.EditorIpcStartNodeEditor(encodedNodeTree, true, true) do sdl.Log("WARNING: FastNoise2 IPC launch failed!")
		}
		if stop do break
		if mode_changed do worker_ctx.mode = requested_mode
		if city_surface_color_changed {
			worker_ctx.city_surface_coloring = city_surface_coloring
			worker_ctx.mesh_dirty = true
		}

		if camera_valid {
			worker_ctx.worker_camera_current = camera
			// Update the camera pointer and frustum as one coherent snapshot. The
			// CBT clipping/projection code must use the same pose as the renderer.
			set_camera(worker_ctx, &worker_ctx.worker_camera_current)
		}
		if reset {
			RAD = radius
			SPLIT_EDGE_PIXELS = split_edge
			MERGE_EDGE_PIXELS = split_edge/2.0
			SPLIT_AREA_PIXELS = split_edge*split_edge
			MERGE_AREA_PIXELS = SPLIT_AREA_PIXELS/2.0
			worker_ctx.seed = seed
			init_context()
		}

		if !paused {
			mesh_changed := false
			for _ in 0..<CBT_ITERATIONS {
				if !create_and_resolve_operations() do break
				mesh_changed = true
			}
			if mesh_changed do worker_ctx.mesh_dirty = true
		}

		sync.mutex_lock(&worker_ctx.worker_mutex)
		worker_ctx.worker_stats = {
			vertex_count = worker_ctx.vertices.levels[0].slots[0],
			triangle_count = worker_ctx.triangles.levels[0].slots[0],
			operation_count = worker_ctx.operationsTree.levels[0].slots[0],
			mode = worker_ctx.mode,
		}
		ready := worker_ctx.mesh_ready
		sync.mutex_unlock(&worker_ctx.worker_mutex)

		if worker_ctx.mesh_dirty && !ready {
			if compact_mesh(worker_ctx) {
				sync.mutex_lock(&worker_ctx.worker_mutex)
				worker_ctx.mesh_ready = true
				worker_ctx.mesh_dirty = false
				sync.mutex_unlock(&worker_ctx.worker_mutex)
			} else {
				sync.mutex_lock(&worker_ctx.worker_mutex)
				worker_ctx.worker_error = true
				worker_ctx.worker_paused = true
				worker_ctx.mesh_dirty = false
				sync.mutex_unlock(&worker_ctx.worker_mutex)
			}
		}
		free_all(context.temp_allocator)
		time.sleep(1 * time.Millisecond)
	}
	if worker_ctx.ipcCtx != nil {
		fn.EditorIpcRelease(worker_ctx.ipcCtx)
		worker_ctx.ipcCtx = nil
	}
}

operation_edge_triangles :: proc(index: i32, direction: Direction) -> (first, second: i32) {
	if index < 0 do return -1, -1

	op := ctx.operations[index]

	switch direction {
	case .OPPOSITE:
		return op.tri_allocation[0], op.tri_allocation[3]
	case .LEFT:
		return op.tri_allocation[1], op.tri_allocation[0]
	case .RIGHT:
		return op.tri_allocation[3], op.tri_allocation[2]
	case .ERROR:
		sdl.Log(fmt.ctprintf("CBT OPERATION DIRECTION FAILURE update={} stage=RESOLVE_EDGE_TRIANGLES index={} direction={}", ctx.topology_update_id, index, direction))
		log_triangle_diagnostic("RESOLVE_EDGE_TRIANGLES", index)
		panic("CBT operation has non-reciprocal neighbour")
	}

	return -1, -1
}

operation_edge_vertex :: proc(index: i32, direction: Direction) -> i32 {
	if index < 0 do return -1

	op := ctx.operations[index]

	switch direction {
	case .OPPOSITE:
		return op.vert_allocation[2]
	case .LEFT:
		return op.vert_allocation[0]
	case .RIGHT:
		return op.vert_allocation[1]
	case .ERROR:
		sdl.Log(fmt.ctprintf("CBT OPERATION DIRECTION FAILURE update={} stage=RESOLVE_EDGE_VERTEX index={} direction={}", ctx.topology_update_id, index, direction))
		log_triangle_diagnostic("RESOLVE_EDGE_VERTEX", index)
		panic("CBT operation has non-reciprocal neighbour")
	}

	return -1
}

compact_mesh :: proc(ctx: ^Context) -> bool {
	vertex_count := ctx.vertices.levels[0].slots[0]
	triangle_count := ctx.triangles.levels[0].slots[0]
	if vertex_count > u32(len(ctx.mesh_vertices)) || triangle_count*3 > u32(len(ctx.mesh_indices)) do return false

	vertex_map := make([]u32, len(ctx.vertices.data), allocator=context.temp_allocator)
	for &index in vertex_map do index = 0xFFFF_FFFF
	origins := make([]u16, vertex_count, allocator=context.temp_allocator)
	normals := make([]hlsl.float3, vertex_count, allocator=context.temp_allocator)

	for i in 0..<vertex_count {
		source_index := to_index(bin_to_slot(&ctx.vertices, i))
		vertex_map[source_index] = i
		source := ctx.vertices.data[source_index]
		ctx.mesh_vertices[i].position = source.position
		origins[i] = 0xFFFF
	}

	for i in 0..<triangle_count {
		source_index := to_index(bin_to_slot(&ctx.triangles, i))
		triangle := ctx.triangles.data[source_index]
		if triangle.corner >= u32(len(vertex_map)) || triangle.left >= u32(len(vertex_map)) || triangle.right >= u32(len(vertex_map)) do return false
		corner := vertex_map[triangle.corner]
		left := vertex_map[triangle.left]
		right := vertex_map[triangle.right]
		if corner == 0xFFFF_FFFF || left == 0xFFFF_FFFF || right == 0xFFFF_FFFF do return false
		ctx.mesh_indices[3*i+0] = corner
		ctx.mesh_indices[3*i+1] = right
		ctx.mesh_indices[3*i+2] = left
		origin_index := cbt_origin(triangle.cbt_data)
		for slot in 0..<3 {
			vertex_index := ctx.mesh_indices[3*i+u32(slot)]
			if origins[vertex_index] != 0xFFFF && origins[vertex_index] != u16(origin_index) do return false
			origins[vertex_index] = u16(origin_index)
		}
		p0 := ctx.mesh_vertices[corner].position
		p1 := ctx.mesh_vertices[right].position
		p2 := ctx.mesh_vertices[left].position
		face_normal := hlsl.cross(p1-p0, p2-p0)
		normals[corner] += face_normal
		normals[left] += face_normal
		normals[right] += face_normal
	}

	for i in 0..<vertex_count {
		origin_index := origins[i]
		if origin_index == 0xFFFF do return false
		origin := ctx.origins[u8(origin_index)]
		position := ctx.mesh_vertices[i].position
		normal := normals[i]
		if hlsl.dot_float3(normal, normal) > 0 do normal = hlsl.normalize(normal)
		else do normal = hlsl.normalize(position - origin.position)
		if hlsl.dot_float3(normal, position-origin.position) < 0 do normal = -normal
		ctx.mesh_vertices[i].normal = normal
		ctx.mesh_vertices[i].colour = calc_mesh_color(position, normal, origin.position, origin.radius)
		if ctx.city_surface_coloring {
			direction := linalg.normalize(position - origin.position)
			_, surface_offset_m, surface_weight := hk.sample_terrain(&ctx.terrain, direction)
			if surface_weight > 0.0 {
				city_colour := calc_city_surface_color(surface_offset_m)
				ctx.mesh_vertices[i].colour.rgb = hlsl.lerp_float3(
					ctx.mesh_vertices[i].colour.rgb,
					city_colour,
					surface_weight,
				)
			}
		}
	}

	ctx.mesh_vertex_count = vertex_count
	ctx.mesh_index_count = triangle_count * 3
	ctx.mesh_planet_count = u32(ctx.origin_count)
	for i in 0..<ctx.mesh_planet_count {
		origin := ctx.origins[i]
		ctx.mesh_planets[i].position_radius.xyz = origin.position
		ctx.mesh_planets[i].position_radius.w   = origin.radius
	}
	return true
}

calc_mesh_color :: proc(pos, nor, origin: hlsl.float3, radius: f32) -> (col: hlsl.float4) {
	col.a = 1.0
	relative_pos := pos - origin
	posnor := hlsl.normalize(relative_pos)
	steep := clamp(hlsl.dot_float3(nor, posnor), 0.0, 1.0)
	steep = hlsl.pow(steep, 5.0)
	mn :: 15000.0
	v := noise.noise_3d_fallback(2026, ([3]f64)(relative_pos.xyz))*0.5 + 0.5
	c := noise.noise_3d_fallback(2027, ([3]f64)(relative_pos.xyz/10000.0))*0.5 + 0.5
	v1 := (noise.noise_3d_fallback(2028, ([3]f64)(relative_pos.xyz/100000.0))*0.5 + 0.5) / 25.0
	v2 := (noise.noise_3d_fallback(2028, ([3]f64)(relative_pos.xyz/100000.0))*0.5 + 0.5) / 25.0
	alttd := hlsl.length(relative_pos)-radius
	snowy := clamp(hlsl.smoothstep(mn, mn+2000+1000*v, alttd), 0.0, 1.0)
	shore := clamp(hlsl.smoothstep(5.0, -5.0, alttd), 0.0, 1.0)
	sea := clamp(hlsl.smoothstep(-50.0, -500.0, alttd), 0.0, 1.0)
	lat := hlsl.dot_float3(posnor, {0,1,0})
	poles := hlsl.smoothstep(0.85-v/25.0, 0.95+v/25.0, abs(lat))
	south_side := hlsl.smoothstep(-0.1-v1, 0.0, lat)
	north_side := 1.0 - hlsl.smoothstep(0.0, +0.1+v2, lat)
	equat := south_side * north_side
	col.rgb = hlsl.lerp_float3({0.237, 0.390, 0.175}, {0.150, 0.650, 0.150}, c)
	col.rgb = hlsl.lerp_float3(col.rgb, {0.588, 0.294, 0.000}, 1.0-steep)
	col.rgb = hlsl.lerp_float3(col.rgb, {1,1,1}, clamp(snowy+poles, 0.0, 1.0))
	col.rgb = hlsl.lerp_float3(col.rgb, {248, 225, 150}/255, clamp(equat+shore, 0.0, 1.0))
	col.rgb = hlsl.lerp_float3(col.rgb, ({42, 75, 90}/255.0) * 2.0, clamp(sea, 0.0, 1.0))
	col.r = hlsl.dot(col.rgb, 1.0/3.0)
	col.g = col.r
	col.b = col.r
	return
}

calc_city_surface_color :: proc(surface_offset_m: f32) -> (colour: hlsl.float3) {
	height := clamp(surface_offset_m, 0.0, 30.0)
	if height < 3.0 {
		return hlsl.lerp_float3({0.22, 0.28, 0.30}, {0.95, 0.82, 0.18}, height/3.0)
	}
	if height < 12.0 {
		return hlsl.lerp_float3({0.95, 0.82, 0.18}, {0.95, 0.30, 0.06}, (height-3.0)/9.0)
	}
	return hlsl.lerp_float3({0.95, 0.30, 0.06}, {0.78, 0.12, 0.78}, (height-12.0)/18.0)
}

Origin :: struct {
	position: [3]f32,
	radius: f32,
	seed: i64,
}

origin_for_triangle :: proc(ctx: ^Context, triangle: ^Triangle) -> Origin {
	return ctx.origins[cbt_origin(triangle.cbt_data)]
}

set_camera :: proc(ctx: ^Context, camera: ^cam.Camera) {
	ctx.camera = camera
	ctx.frustum = cam.frustum_from_camera(camera)
}
Mode :: enum { None, Thin, Normal, Longrays }
Triangle :: struct {
	corner, left, right: u32,
	oppositen, leftn, rightn: i32,
	cbt_data: u64, // 1 = left, 0 = right
	cbt_depth: u8,
}
Operation :: struct {
	type: OPType, // split>keep>merge
	form: OPForm, // left-right       : always do middle
	/*
		 left__2__right
		   \  /|\  /
			\/ | \/
		   0 \ | / 1
			  \|/
			corner

		slot 0 is middle CL,
		slot 1 is middle CR,
		slot 2 is middle LR,
When starting from an ordinary triangle, an operation
should only ever need 1 vertex allocation slot
	*/
	vert_allocation: [3]i32,
	/*
		 left_____right
		   \0 /|\ 3/
			\/ | \/
			 \1|2/
			  \|/
			corner

		slot 0 is lefttop,
		slot 1 is leftbottom,
		slot 2 is rightbottom,
		slot 3 is rightop,
	*/
	tri_allocation:  [4]i32,
	oppositen, leftn, rightn: i32,
	deallocate_vertex: i32,
}
InvalidOp := Operation{.INVALID,.MIDDLE,{-1,-1,-1},{-1,-1,-1,-1},-1,-1,-1,-1}

// Type
OPType :: enum u8 {
	MERGE = 0b00,  // 0
	KEEP  = 0b01,  // 1
	SPLIT = 0b10,  // 2
	_SPLIT = 0b11, // 3 (overridden)
	INVALID = 0b100,
}
// Form
OPForm :: enum u8 {
	MIDDLE = 0b00, // 0
	RIGHT  = 0b01, // 1
	LEFT   = 0b10, // 2
	BOTH   = 0b11, // 3
}
Direction :: enum u8 {
	ERROR, OPPOSITE, LEFT, RIGHT,
}


create_and_resolve_operations :: proc() -> bool {
	ctx.topology_update_id += 1
	mimic_sumreduction_tree(&ctx.triangles, &ctx.operationsTree)

	operations_calculate(ctx)	// <- decides subdivision or decimation
	operations_propagate(ctx)	// <- split conformity, then merge-diamond validation
	ctx.vertex_allocation_count = count_vertex_allocations(ctx)
	ctx.vertex_allocation_indices = make([]u32, ctx.vertex_allocation_count, allocator=context.temp_allocator)
	ctx.vertex_allocation_origins = make([]u8, ctx.vertex_allocation_count, allocator=context.temp_allocator)
	ctx.vertex_allocation_written = 0
	operations_allocate(ctx)	// <- allocates splits and records merge aliases
	if ctx.vertex_allocation_written != ctx.vertex_allocation_count {
		panic("CBT vertex allocation count did not match allocated vertices")
	}
	operations_resolve(ctx)	// <- writes resulting triangles and next-frame neighbours
	merged_triangle_count := operations_commit_merges(ctx)
	//validate_triangle_topology(ctx)
	apply_terrain_to_allocated_vertices(ctx)

	has_split := false
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		t := ctx.operations[i].type
		if t == .SPLIT || t == ._SPLIT {
			has_split = true
			break
		}
	}
	return has_split || merged_triangle_count > 0
}
triangle_is_allocated :: proc(index: i32) -> bool {
	if index < 0 || int(index) >= len(ctx.triangles.data) do return false
	slot, bit := from_index(int(index))
	if slot < 0 || slot >= len(ctx.triangles.bitfields) do return false
	return (ctx.triangles.bitfields[slot] & (u64(1) << bit)) != 0
}

triangle_edge_vertices :: proc(tri: Triangle, direction: Direction) -> (a, b: u32) {
	switch direction {
	case .OPPOSITE: return tri.left, tri.right
	case .LEFT:     return tri.corner, tri.left
	case .RIGHT:    return tri.corner, tri.right
	case .ERROR:    return 0, 0
	}
	return 0, 0
}

triangle_neighbour_index :: proc(tri: Triangle, direction: Direction) -> i32 {
	switch direction {
	case .OPPOSITE: return tri.oppositen
	case .LEFT:     return tri.leftn
	case .RIGHT:    return tri.rightn
	case .ERROR:    return -1
	}
	return -1
}

same_edge :: proc(a, b, c, d: u32) -> bool {
	return (a == c && b == d) || (a == d && b == c)
}

// Emit one safe, generic record for any triangle index involved in a topology
// failure. An index may refer to a boundary, freed slot, out-of-range value, or
// an allocated triangle. Do not dereference it until its range has been checked.
log_triangle_diagnostic :: proc(role: string, index: i32) {
	if index < 0 {
		sdl.Log(fmt.ctprintf(
			"CBT DIAG update={} role={} triangle={} state=BOUNDARY",
			ctx.topology_update_id, role, index,
		))
		return
	}
	if int(index) >= len(ctx.triangles.data) {
		sdl.Log(fmt.ctprintf(
			"CBT DIAG update={} role={} triangle={} state=OUT_OF_RANGE triangle_capacity={}",
			ctx.topology_update_id, role, index, len(ctx.triangles.data),
		))
		return
	}

	tri := ctx.triangles.data[index]
	allocated := triangle_is_allocated(index)
	sdl.Log(fmt.ctprintf(
		"CBT DIAG update={} role={} triangle={} allocated={} id={} origin={} path={} depth={} vertices=({}, {}, {}) neighbours=({}, {}, {})",
		ctx.topology_update_id, role, index, allocated,
		tri.cbt_data, cbt_origin(tri.cbt_data), cbt_path(tri.cbt_data), tri.cbt_depth,
		tri.corner, tri.left, tri.right,
		tri.oppositen, tri.leftn, tri.rightn,
	))
	directions := [3]Direction{.OPPOSITE, .LEFT, .RIGHT}
	for d in directions {
		a, b := triangle_edge_vertices(tri, d)
		ref := triangle_neighbour_index(tri, d)
		sdl.Log(fmt.ctprintf(
			"CBT DIAG update={} role={} triangle={} edge={} vertices=({}, {}) neighbour={} neighbour_allocated={}",
			ctx.topology_update_id, role, index, d, a, b, ref,
			triangle_is_allocated(ref),
		))
	}

	if int(index) < len(ctx.operations) {
		op := ctx.operations[index]
		sdl.Log(fmt.ctprintf(
			"CBT DIAG update={} role={} operation={} type={} form={} op_neighbours=({}, {}, {}) tri_alloc=({}, {}, {}, {}) vert_alloc=({}, {}, {}) deallocate_vertex={}",
			ctx.topology_update_id, role, index, op.type, op.form,
			op.oppositen, op.leftn, op.rightn,
			op.tri_allocation[0], op.tri_allocation[1], op.tri_allocation[2], op.tri_allocation[3],
			op.vert_allocation[0], op.vert_allocation[1], op.vert_allocation[2], op.deallocate_vertex,
		))
	} else {
		sdl.Log(fmt.ctprintf(
			"CBT DIAG update={} role={} operation={} state=OUT_OF_RANGE operation_capacity={}",
			ctx.topology_update_id, role, index, len(ctx.operations),
		))
	}
}

// Reports both sides of a failed adjacency, all three edges of the reported
// neighbour, and the triangles those edge slots currently reference. This is
// deliberately data-driven: no physical triangle index is assumed.
log_triangle_topology_failure :: proc(stage: string, index: i32, direction: Direction, neighbour: i32, reciprocal: Direction) {
	sdl.Log(fmt.ctprintf(
		"CBT TOPOLOGY FAILURE update={} stage={} triangle={} direction={} neighbour={} reciprocal={} neighbour_allocated={}",
		ctx.topology_update_id, stage, index, direction, neighbour, reciprocal,
		triangle_is_allocated(neighbour),
	))
	log_triangle_diagnostic("SOURCE", index)
	log_triangle_diagnostic("REPORTED_NEIGHBOUR", neighbour)

	if index >= 0 && int(index) < len(ctx.triangles.data) {
		self := ctx.triangles.data[index]
		self_a, self_b := triangle_edge_vertices(self, direction)
		sdl.Log(fmt.ctprintf(
			"CBT DIAG update={} stage={} source_edge={} vertices=({}, {})",
			ctx.topology_update_id, stage, direction, self_a, self_b,
		))
		directions := [3]Direction{.OPPOSITE, .LEFT, .RIGHT}
		for d in directions {
			ref := triangle_neighbour_index(self, d)
			if d != direction && ref >= 0 {
				log_triangle_diagnostic("SOURCE_OTHER_EDGE_TARGET", ref)
			}
		}
	}

	if neighbour >= 0 && int(neighbour) < len(ctx.triangles.data) {
		other := ctx.triangles.data[neighbour]
		directions := [3]Direction{.OPPOSITE, .LEFT, .RIGHT}
		for d in directions {
			a, b := triangle_edge_vertices(other, d)
			ref := triangle_neighbour_index(other, d)
			points_back := ref == index
			shares_source_edge := false
			if index >= 0 && int(index) < len(ctx.triangles.data) {
				self := ctx.triangles.data[index]
				self_a, self_b := triangle_edge_vertices(self, direction)
				shares_source_edge = same_edge(self_a, self_b, a, b)
			}
			sdl.Log(fmt.ctprintf(
				"CBT DIAG update={} stage={} neighbour_edge={} vertices=({}, {}) referenced_triangle={} referenced_allocated={} points_back={} matches_source_edge={}",
				ctx.topology_update_id, stage, d, a, b, ref,
				triangle_is_allocated(ref), points_back, shares_source_edge,
			))
			if ref >= 0 && ref != index {
				log_triangle_diagnostic("NEIGHBOUR_EDGE_TARGET", ref)
			}
		}
	}
}

// Validate the SumReductionTree's occupancy metadata independently of its
// bin_to_slot enumerator. This is useful after deferred deallocation because
// bin_to_slot can only be trusted when every aggregate count matches the
// actual leaf bitfields.
validate_triangle_tree_metadata :: proc(ctx: ^Context) -> (valid: bool) {
	valid = true
	if len(ctx.triangles.levels) == 0 || len(ctx.triangles.bitfields) == 0 {
		sdl.Log(fmt.ctprintf(
			"CBT TREE update={} state=INVALID_STORAGE levels={} bitfields={}",
			ctx.topology_update_id, len(ctx.triangles.levels), len(ctx.triangles.bitfields),
		))
		return false
	}

	last_level_index := len(ctx.triangles.levels) - 1
	active_count: u64 = 0

	// Each leaf count must equal the number of set bits in its bitfield.
	for slot in 0..<len(ctx.triangles.bitfields) {
		bitfield := ctx.triangles.bitfields[slot]
		leaf_count: u32 = 0
		for bit in 0..<64 {
			if (bitfield & (u64(1) << u8(bit))) != 0 {
				leaf_count += 1
			}
		}
		active_count += u64(leaf_count)

		stored_leaf_count := ctx.triangles.levels[last_level_index].slots[slot]
		if stored_leaf_count != leaf_count {
			valid = false
			sdl.Log(fmt.ctprintf(
				"CBT TREE LEAF_MISMATCH update={} slot={} bitfield={} bit_count={} stored_count={}",
				ctx.topology_update_id, slot, bitfield, leaf_count, stored_leaf_count,
			))
		}
	}

	root_count := ctx.triangles.levels[0].slots[0]
	if active_count != u64(root_count) {
		valid = false
		sdl.Log(fmt.ctprintf(
			"CBT TREE ROOT_MISMATCH update={} root_count={} bitfield_count={}",
			ctx.topology_update_id, root_count, active_count,
		))
	}

	// Every internal node must equal the sum of its two children.
	for level_index in 0..<(len(ctx.triangles.levels) - 1) {
		parent := ctx.triangles.levels[level_index].slots
		children := ctx.triangles.levels[level_index + 1].slots
		for node in 0..<len(parent) {
			left_count := children[node * 2]
			right_count := children[node * 2 + 1]
			expected_count := left_count + right_count
			if parent[node] != expected_count {
				valid = false
				sdl.Log(fmt.ctprintf(
					"CBT TREE NODE_MISMATCH update={} level={} node={} stored_count={} child_sum={} left_count={} right_count={}",
					ctx.topology_update_id, level_index, node, parent[node], expected_count,
					left_count, right_count,
				))
			}
		}
	}

	// Compare the tree's rank-to-index mapping against a direct scan of the
	// actual bitfields. Do not use this mapping for the topology validation
	// below: this loop is specifically checking whether the mapping is sound.
	if active_count == u64(root_count) {
		rank: u32 = 0
		for slot in 0..<len(ctx.triangles.bitfields) {
			bitfield := ctx.triangles.bitfields[slot]
			for bit in 0..<64 {
				if (bitfield & (u64(1) << u8(bit))) == 0 do continue

				expected_index := to_index(slot, u8(bit))
				mapped_slot, mapped_bit := bin_to_slot(&ctx.triangles, rank)
				mapped_index := to_index(mapped_slot, mapped_bit)
				if mapped_index != expected_index {
					valid = false
					mapped_leaf_bits: u64 = 0
					if mapped_slot >= 0 && mapped_slot < len(ctx.triangles.bitfields) {
						mapped_leaf_bits = ctx.triangles.bitfields[mapped_slot]
					}
					sdl.Log(fmt.ctprintf(
						"CBT TREE RANK_MISMATCH update={} rank={} expected_index={} mapped_index={} mapped_slot={} mapped_bit={} mapped_leaf_bits={}",
						ctx.topology_update_id, rank, expected_index, mapped_index,
						mapped_slot, mapped_bit, mapped_leaf_bits,
					))
				}
				rank += 1
			}
		}
	}

	return
}

validate_triangle_topology :: proc(ctx: ^Context) {
	tree_metadata_valid := validate_triangle_tree_metadata(ctx)
	directions := [3]Direction{.OPPOSITE, .LEFT, .RIGHT}

	// Enumerate actual allocated triangles directly from the leaf bitfields.
	// This avoids treating a freed slot returned by a corrupt rank map as live.
	for slot in 0..<len(ctx.triangles.bitfields) {
		bitfield := ctx.triangles.bitfields[slot]
		for bit in 0..<64 {
			if (bitfield & (u64(1) << u8(bit))) == 0 do continue

			index := i32(to_index(slot, u8(bit)))
			tri := ctx.triangles.data[index]
			for direction in directions {
				neighbour := triangle_neighbour_index(tri, direction)
				if neighbour < 0 do continue

				// Check range/allocation before check_directiont dereferences the
				// neighbour's Triangle record.
				if !triangle_is_allocated(neighbour) {
					log_triangle_topology_failure("POST_COMMIT", index, direction, neighbour, .ERROR)
					panic("CBT topology references an unallocated triangle")
				}

				_, reciprocal := check_directiont(index, direction)
				if reciprocal == .ERROR {
					log_triangle_topology_failure("POST_COMMIT", index, direction, neighbour, reciprocal)
					panic("CBT topology neighbour is not reciprocal")
				}
			}
		}
	}

	if !tree_metadata_valid {
		sdl.Log(fmt.ctprintf(
			"CBT TREE FAILURE update={} topology_scan=COMPLETED active_bitfields_were_used=true",
			ctx.topology_update_id,
		))
		panic("CBT SumReductionTree occupancy metadata is inconsistent")
	}
}

operations_calculate :: proc(ctx: ^Context) {
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		op := &ctx.operations[i]
		//testInViewFrustum
		//backFaceCulling
		//triangleEdgeLengthLimit +/- some bounds
		//triangleViewAreaLimit +/- some bounds
		op.type = .KEEP
		op.form = .MIDDLE
		op.oppositen = ctx.triangles.data[i].oppositen
		op.leftn = ctx.triangles.data[i].leftn
		op.rightn = ctx.triangles.data[i].rightn
	}
	if ctx.camera == nil do return
	ctx.frustum = cam.frustum_from_camera(ctx.camera)
	//sync.atomic_or(&ctx.operations[0].type, .SPLIT)
	
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		op := &ctx.operations[i]
		tri := &ctx.triangles.data[i]
		C := ctx.vertices.data[tri.corner].position
		L := ctx.vertices.data[tri.left].position
		R := ctx.vertices.data[tri.right].position

		if tri.cbt_depth < 8 {
			op.type = .SPLIT
			continue
		}
		if tri.cbt_depth > CBT_MAXDEPTH {
			op.type = .MERGE
			continue
		}

		points := [3]cam.Camera_Point{
			cam.to_camera_space(&ctx.frustum, C),
			cam.to_camera_space(&ctx.frustum, L),
			cam.to_camera_space(&ctx.frustum, R),
		}
		if cam.is_backfacing(&ctx.frustum, points[0], points[2], points[1]) {
			op.type = .MERGE
		//} else if cam.triangle_far_outside(&ctx.frustum, points) {
		//	sync.atomic_or(&op.type, .MERGE)
		} else {
			visible_points, visible_count, clip_ok := cam.clip_triangle(&ctx.frustum, points)
			if !clip_ok {
				//  sync.atomic_or(&op.type, .KEEP)
				op.type = .KEEP
				continue
			}
			if visible_count < 3 {
				op.type = .MERGE
				continue
			}

			//max_edge_pixels := cam.max_projected_edge(&ctx.frustum, points)
			//if max_edge_pixels > SPLIT_EDGE_PIXELS {
			//	sync.atomic_or(&op.type, .SPLIT)
			//	continue
			//}

			visible_area_pixels := cam.projected_area(&ctx.frustum, visible_points[:visible_count])
			if visible_area_pixels >= SPLIT_AREA_PIXELS && tri.cbt_depth < CBT_MAXDEPTH {
				op.type = .SPLIT
			} else if visible_area_pixels <= MERGE_AREA_PIXELS {
				op.type = .MERGE
			} else {
				op.type = .KEEP
			}
		}

		/*
		// Backup
		inside,dist := false, f32(0)
		if !inside do continue

		lod_coeff := 0.005
		t := linalg.log2(1.0 + f64(dist) * lod_coeff)
		t = clamp(t, 0.0, 1.0)
		max_depth := u8(clamp(int(linalg.lerp(30.0,0.0,t)), 0, 30))
		
		if tri.cbt_depth < max_depth+1      do sync.atomic_or(&op.type, .SPLIT)
		else if tri.cbt_depth > max_depth-1 do sync.atomic_or(&op.type, .MERGE)
		else do sync.atomic_or(&op.type, .KEEP)
		*/
	}
}

operations_propagate :: proc(ctx: ^Context) {
	// Splits have precedence. Finish all conformity propagation before testing merges.
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		t := ctx.operations[i].type
		if t == .SPLIT || t == ._SPLIT do propagate_op(i32(i))
	}
	operations_validate_merges(ctx)
}

operations_allocate :: proc(ctx: ^Context) {
	// First initialise every operation and allocate all split resources.
	// Merge aliases are applied only after this pass so later calls to allocate_op
	// cannot overwrite an alias or deallocation marker written by another triangle.
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		allocate_op(i32(i))
	}
	operations_allocate_merges(ctx)
}

Merge_Diamond :: struct {
	pair, opposite1, opposite2: i32,
}

same_cbt_siblings :: proc(a, b: i32) -> bool {
	if a < 0 || b < 0 do return false
	ta := ctx.triangles.data[a]
	tb := ctx.triangles.data[b]
	return ta.cbt_depth == tb.cbt_depth &&
		cbt_parent_data(ta.cbt_data) == cbt_parent_data(tb.cbt_data) &&
		(ta.cbt_data&1) != (tb.cbt_data&1)
}

// A merge restores each child's OPPOSITE edge as one complete parent edge.
// Reject the diamond if the triangle across any such edge is splitting that
// edge into two children; otherwise the merged parent would have a one-to-many
// neighbour relationship that Triangle cannot represent.
merge_outer_edge_is_conforming :: proc(index: i32) -> bool {
	neighbour, neighbour_direction := check_directiont(index, .OPPOSITE)
	if neighbour < 0 do return true
	if neighbour_direction == .ERROR do return false

	neighbour_op := ctx.operations[neighbour]
	if neighbour_op.type != .SPLIT && neighbour_op.type != ._SPLIT do return true

	switch neighbour_direction {
	case .OPPOSITE:
		// The middle split always subdivides the OPPOSITE edge.
		return false
	case .LEFT:
		return neighbour_op.form&.LEFT != .LEFT
	case .RIGHT:
		return neighbour_op.form&.RIGHT != .RIGHT
	case .ERROR:
		return false
	}
	return false
}

find_merge_diamond :: proc(index: i32) -> (diamond: Merge_Diamond, valid: bool) {
	diamond = {-1, -1, -1}
	if index < 0 do return
	tri := ctx.triangles.data[index]
	dirA: Direction = tri.cbt_data&1 == 0 ? .RIGHT : .LEFT
	dirB: Direction = tri.cbt_data&1 == 0 ? .LEFT : .RIGHT

	pair, pairdir := check_directiont(index, dirA)
	if pair < 0 || pairdir != dirB || !same_cbt_siblings(index, pair) do return

	opposite1, opposite_dir1 := check_directiont(index, dirB)
	opposite2, opposite_dir2 := check_directiont(pair, dirA)
	if opposite1 < 0 || opposite2 < 0 do return
	if opposite_dir1 != dirA || opposite_dir2 != dirB do return
	if !same_cbt_siblings(opposite1, opposite2) do return

	// The child on the opposite side of the same half-edge has the same
	// child bit as pair; the other child is the twin survivor.
	tri_pair_data := ctx.triangles.data[pair].cbt_data
	opposite1_data := ctx.triangles.data[opposite1].cbt_data
	opposite2_data := ctx.triangles.data[opposite2].cbt_data
	if (opposite1_data&1) != (tri_pair_data&1) do return
	if (opposite2_data&1) != (tri.cbt_data&1) do return

	// Confirm the two opposite triangles are mutually connected as the twin pair.
	twin1, twin_dir1 := check_directiont(opposite1, dirB)
	twin2, twin_dir2 := check_directiont(opposite2, dirA)
	if twin1 != opposite2 || twin_dir1 != dirA do return
	if twin2 != opposite1 || twin_dir2 != dirB do return

	tri_pair := ctx.triangles.data[pair]
	opposite_tri1 := ctx.triangles.data[opposite1]
	opposite_tri2 := ctx.triangles.data[opposite2]
	// A valid diamond consists of four same-depth children sharing the same
	// midpoint at their corners. This also makes the single vertex deallocation safe.
	if tri_pair.cbt_depth != tri.cbt_depth do return
	if opposite_tri1.cbt_depth != tri.cbt_depth || opposite_tri2.cbt_depth != tri.cbt_depth do return
	if tri.corner != tri_pair.corner || tri.corner != opposite_tri1.corner || tri.corner != opposite_tri2.corner do return
	origin := cbt_origin(tri.cbt_data)
	if cbt_origin(tri_pair.cbt_data) != origin ||
		cbt_origin(opposite_tri1.cbt_data) != origin ||
		cbt_origin(opposite_tri2.cbt_data) != origin { return }

	// The four outer edges become full edges of the two merged parents.
	// Every adjacent triangle must therefore leave its corresponding edge
	// unsplit in this update.
	if !merge_outer_edge_is_conforming(index) ||
		!merge_outer_edge_is_conforming(pair) ||
		!merge_outer_edge_is_conforming(opposite1) ||
		!merge_outer_edge_is_conforming(opposite2) { return }

	diamond = {pair, opposite1, opposite2}
	valid = true
	return
}

reject_merge :: proc(index: i32) {
	if index >= 0 && ctx.operations[index].type == .MERGE {
		ctx.operations[index].type = .KEEP
	}
}

operations_validate_merges :: proc(ctx: ^Context) {
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		index := i32(to_index(bin_to_slot(&ctx.operationsTree, I)))
		if ctx.operations[index].type != .MERGE do continue
		diamond, valid := find_merge_diamond(index)
		if !valid {
			reject_merge(index)
			continue
		}
		if ctx.operations[diamond.pair].type != .MERGE ||
			ctx.operations[diamond.opposite1].type != .MERGE ||
			ctx.operations[diamond.opposite2].type != .MERGE {
			reject_merge(index)
			reject_merge(diamond.pair)
			reject_merge(diamond.opposite1)
			reject_merge(diamond.opposite2)
		}
	}
}

operations_allocate_merges :: proc(ctx: ^Context) {
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		index := i32(to_index(bin_to_slot(&ctx.operationsTree, I)))
		tri := ctx.triangles.data[index]
		if ctx.operations[index].type != .MERGE || tri.cbt_data&1 == 0 do continue

		diamond, valid := find_merge_diamond(index)
		if !valid do continue
		if ctx.operations[diamond.pair].type != .MERGE ||
			ctx.operations[diamond.opposite1].type != .MERGE ||
			ctx.operations[diamond.opposite2].type != .MERGE { continue }

		// Process each diamond once, using the lower-index left-child survivor.
		// For a bit-1 child, pair is the bit-0 child; opposite2 is the twin bit-1 child.
		if index > diamond.opposite2 do continue

		survivor_a := index
		removed_a := diamond.pair
		removed_b := diamond.opposite1
		survivor_b := diamond.opposite2
		tri_a := ctx.triangles.data[survivor_a]
		tri_removed_a := ctx.triangles.data[removed_a]
		tri_b := ctx.triangles.data[survivor_b]
		tri_removed_b := ctx.triangles.data[removed_b]

		op_a := &ctx.operations[survivor_a]
		op_removed_a := &ctx.operations[removed_a]
		op_b := &ctx.operations[survivor_b]
		op_removed_b := &ctx.operations[removed_b]

		// The bit-1 child survives. Its sibling's left vertex is the parent's
		// missing right vertex when restoring the original parent winding.
		op_a.vert_allocation[0] = i32(tri_removed_a.left)
		op_b.vert_allocation[0] = i32(tri_removed_b.left)

		// Every edge reference to a removed child resolves to its survivor.
		op_removed_a.tri_allocation = {survivor_a, survivor_a, survivor_a, survivor_a}
		op_removed_b.tri_allocation = {survivor_b, survivor_b, survivor_b, survivor_b}
		op_a.tri_allocation = {survivor_a, survivor_a, survivor_a, survivor_a}
		op_b.tri_allocation = {survivor_b, survivor_b, survivor_b, survivor_b}

		// Parent topology: its opposite edge joins the twin parent; its left and
		// right edges are inherited from the two children opposite edges.
		op_a.oppositen = survivor_b
		op_a.leftn = tri_a.oppositen
		op_a.rightn = tri_removed_a.oppositen
		op_b.oppositen = survivor_a
		op_b.leftn = tri_b.oppositen
		op_b.rightn = tri_removed_b.oppositen

		// Store the one shared midpoint on exactly one removed operation. Deallocation
		// is deferred until every operation has resolved its neighbour references.
		op_removed_a.deallocate_vertex = i32(tri_a.corner)
	}
}

count_vertex_allocations :: proc(ctx: ^Context) -> (count: int) {
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		index := i32(to_index(bin_to_slot(&ctx.operationsTree, I)))
		op := &ctx.operations[index]
		if op.type != .SPLIT && op.type != ._SPLIT do continue

		if op.form&.MIDDLE == .MIDDLE && owns_vertex_allocation(index, .OPPOSITE) do count += 1
		if op.form&.LEFT == .LEFT && owns_vertex_allocation(index, .LEFT) do count += 1
		if op.form&.RIGHT == .RIGHT && owns_vertex_allocation(index, .RIGHT) do count += 1
	}
	return
}
owns_vertex_allocation :: proc(index: i32, direction: Direction) -> bool {
	self := &ctx.triangles.data[index]
	other_index, other_direction := check_directiont(index, direction)
	switch direction {
	case .OPPOSITE:
		return other_index < 0 || other_direction != .OPPOSITE || self.cbt_data&1 == 1
	case .LEFT:
		return other_index < 0 || (other_direction == .LEFT && index > other_index)
	case .RIGHT:
		return other_index < 0 || (other_direction == .RIGHT && index > other_index)
	case .ERROR:
		unreachable()
	}
	return false
}
record_vertex_allocation :: proc(vertex_index: int, origin_index: u8) {
	if ctx.vertex_allocation_written >= ctx.vertex_allocation_count {
		panic("CBT allocated more vertices than counted")
	}
	slot := ctx.vertex_allocation_written
	ctx.vertex_allocation_indices[slot] = u32(vertex_index)
	ctx.vertex_allocation_origins[slot] = origin_index
	ctx.vertex_allocation_written += 1
}
apply_terrain_to_allocated_vertices :: proc(ctx: ^Context) {
	count := ctx.vertex_allocation_count
	if count == 0 do return

	for i in 0..<count {
		vertex_index := ctx.vertex_allocation_indices[i]
		origin := ctx.origins[ctx.vertex_allocation_origins[i]]
		position := ctx.vertices.data[vertex_index].position
		relative := position - origin.position
		direction := linalg.normalize(relative)
		terrain_m, surface_offset_m, _ := hk.sample_terrain(&ctx.terrain, direction)
		pivot := ctx.terrain.vertical_pivot_m
		height := pivot + (terrain_m-pivot)*ctx.terrain.terrain_vertical_exaggeration
		height = (surface_offset_m/RADE)*origin.radius
		ctx.vertices.data[vertex_index].position = origin.position + direction*(origin.radius+height)
	}
}
operations_resolve :: proc(ctx: ^Context) {
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		resolve_op(i32(i))
	}
}
operation_reference_maps_to :: proc(reference_index, target_index: i32) -> bool {
	if reference_index < 0 || target_index < 0 do return false
	if reference_index == target_index do return true
	reference := ctx.operations[reference_index]
	return reference.type == .MERGE && reference.tri_allocation[0] == target_index
}

check_direction :: proc(index: i32, direction: Direction) -> (other_index: i32=-1, other_direction: Direction=.ERROR) {
	if index < 0 do return
	self := ctx.operations[index]
	switch direction {
	case .ERROR: unreachable()
	case .OPPOSITE: other_index = self.oppositen
	case .LEFT: other_index = self.leftn
	case .RIGHT: other_index = self.rightn
	}
	if other_index >= 0 {
		other := ctx.operations[other_index]
		// A reference may still point at a child removed by this update. Resolve
		// it to the surviving parent before checking the reciprocal edge.
		if other.type == .MERGE && other.tri_allocation[0] != other_index {
			other_index = other.tri_allocation[0]
			other = ctx.operations[other_index]
		}
		if operation_reference_maps_to(other.oppositen, index) do other_direction = .OPPOSITE
		else if operation_reference_maps_to(other.leftn, index) do other_direction = .LEFT
		else if operation_reference_maps_to(other.rightn, index) do other_direction = .RIGHT
	}
	return
}

operation_neighbour_result :: proc(index: i32, direction: Direction) -> i32 {
	other_index, other_direction := check_direction(index, direction)
	if other_index < 0 do return -1
	other := ctx.operations[other_index]
	switch other_direction {
	case .OPPOSITE: return other.tri_allocation[0]
	case .LEFT: return other.tri_allocation[1]
	case .RIGHT: return other.tri_allocation[3]
	case .ERROR: return -1
	}
	return -1
}
check_directiont :: proc(index: i32, direction: Direction) -> (other_index: i32=-1, other_direction: Direction=.ERROR) {
	if index < 0 || int(index) >= len(ctx.triangles.data) do return

	self := ctx.triangles.data[index]
	switch direction {
	case .ERROR: return
	case .OPPOSITE: other_index = self.oppositen
	case .LEFT: other_index = self.leftn
	case .RIGHT: other_index = self.rightn
	}

	if other_index >= 0 && int(other_index) < len(ctx.triangles.data) {
		other := ctx.triangles.data[other_index]
		if other.oppositen == index do other_direction = .OPPOSITE
		else if other.leftn == index do other_direction = .LEFT
		else if other.rightn == index do other_direction = .RIGHT
	}
	return
}


propagate_op :: proc(index: i32) {
	if index < 0 do return
	op := &ctx.operations[index]
	if op.type != .SPLIT && op.type != ._SPLIT do return

	other_index, other_direction := check_directiont(index, .OPPOSITE)
	if other_index < 0 do return
	oop := &ctx.operations[other_index]
	oop.type |= .SPLIT
	if other_direction == .OPPOSITE do return
	if other_direction == .LEFT do oop.form |= .LEFT
	else if other_direction == .RIGHT do oop.form |= .RIGHT
	else {
		log_triangle_topology_failure("SPLIT_PROPAGATION", index, .OPPOSITE, other_index, other_direction)
		panic("CBT neighbour topology is not reciprocal")
	}
	propagate_op(other_index)
}

/*
Ensure that when allocating a split, if the shared edge neighbour is -1, take ownership regardless,
if between a L and R tri, L takes precedence.
*/
allocate_op :: proc(index: i32) {
	if index < 0 do return
	op := &ctx.operations[index]
	self := &ctx.triangles.data[index]
	op.vert_allocation = {-1, -1, -1}
	op.tri_allocation = {index, index, index, index}
	op.deallocate_vertex = -1

	if op.type == .SPLIT || op.type == ._SPLIT {
		if owns_vertex_allocation(index, .OPPOSITE) {
			vertex_index := to_index(allocate(&ctx.vertices))
			op.vert_allocation[2] = i32(vertex_index)
			record_vertex_allocation(vertex_index, cbt_origin(self.cbt_data))
			left := ctx.vertices.data[self.left]
			right := ctx.vertices.data[self.right]
			middle := split_vert(left, right)
			ctx.vertices.data[vertex_index] = middle
		}
		op.tri_allocation[3] = i32(to_index(allocate(&ctx.triangles)))
		op.tri_allocation[2] = op.tri_allocation[3]

		if op.form&.LEFT == .LEFT {
			if owns_vertex_allocation(index, .LEFT) {
				vertex_index := to_index(allocate(&ctx.vertices))
				op.vert_allocation[0] = i32(vertex_index)
				record_vertex_allocation(vertex_index, cbt_origin(self.cbt_data))
				left := ctx.vertices.data[self.left]
				corner := ctx.vertices.data[self.corner]
				middle := split_vert(left, corner)
				ctx.vertices.data[vertex_index] = middle
			}
			op.tri_allocation[1] = i32(to_index(allocate(&ctx.triangles)))
		}
		if op.form&.RIGHT == .RIGHT {
			if owns_vertex_allocation(index, .RIGHT) {
				vertex_index := to_index(allocate(&ctx.vertices))
				op.vert_allocation[1] = i32(vertex_index)
				record_vertex_allocation(vertex_index, cbt_origin(self.cbt_data))
				right := ctx.vertices.data[self.right]
				corner := ctx.vertices.data[self.corner]
				middle := split_vert(right, corner)
				ctx.vertices.data[vertex_index] = middle
			}
			op.tri_allocation[2] = i32(to_index(allocate(&ctx.triangles)))
		}
	}
}

operations_commit_merges :: proc(ctx: ^Context) -> (removed_count: u32) {
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		index := to_index(bin_to_slot(&ctx.operationsTree, I))
		op := ctx.operations[index]
		if op.type != .MERGE || op.tri_allocation[0] == i32(index) do continue

		// This old child is now an alias of its bit-1 sibling.
		deallocate(&ctx.triangles, from_index(index))
		removed_count += 1
		if op.deallocate_vertex >= 0 {
			deallocate(&ctx.vertices, from_index(int(op.deallocate_vertex)))
		}
	}
	return
}

resolve_op :: proc(index: i32) {
	if index < 0 do return
	op := ctx.operations[index]
	self := &ctx.triangles.data[index]

	if op.type == .MERGE {
		// Bit-1 children are the two surviving parent records. Bit-0 children
		// are aliases and are deallocated only after every operation resolves.
		if self.cbt_data&1 == 1 && op.tri_allocation[0] == index {
			if op.vert_allocation[0] < 0 do panic("CBT merge survivor has no parent vertex")
			self.corner = self.left
			self.left = self.right
			self.right = u32(op.vert_allocation[0])
			self.oppositen = operation_neighbour_result(index, .OPPOSITE)
			self.leftn = operation_neighbour_result(index, .LEFT)
			self.rightn = operation_neighbour_result(index, .RIGHT)
			self.cbt_data = cbt_parent_data(self.cbt_data)
			self.cbt_depth -= 1
		}
		return
	}

	oppositen, opposited := check_direction(index, .OPPOSITE)
	leftn, leftd := check_direction(index, .LEFT)
	rightn, rightd := check_direction(index, .RIGHT)
	//opop    := (oppositen>=0) ? ctx.operations[oppositen] : InvalidOp
	//leftop  := (leftn    >=0) ? ctx.operations[leftn    ] : InvalidOp
	//rightop := (rightn   >=0) ? ctx.operations[rightn   ] : InvalidOp
	//vi0 := i32(op.vert_allocation[0]<0 ? (leftd     == .OPPOSITE ? leftop.vert_allocation[2]  : (leftd     == .RIGHT ? leftop.vert_allocation[1]  : leftop.vert_allocation[0] )) : op.vert_allocation[0])
	//vi1 := i32(op.vert_allocation[1]<0 ? (rightd    == .OPPOSITE ? rightop.vert_allocation[2] : (rightd    == .RIGHT ? rightop.vert_allocation[1] : rightop.vert_allocation[0])) : op.vert_allocation[1])
	//vi2 := i32(op.vert_allocation[2]<0 ? (opposited == .OPPOSITE ? opop.vert_allocation[2]    : (opposited == .RIGHT ? opop.vert_allocation[1]    : opop.vert_allocation[0]   )) : op.vert_allocation[2])
	vi0 := op.vert_allocation[0]
	vi1 := op.vert_allocation[1]
	vi2 := op.vert_allocation[2]
	
	if vi0 < 0 do vi0 = operation_edge_vertex(leftn, leftd)
	if vi1 < 0 do vi1 = operation_edge_vertex(rightn, rightd)
	if vi2 < 0 do vi2 = operation_edge_vertex(oppositen, opposited)
	
	v0 := u32(vi0)
	v1 := u32(vi1)
	v2 := u32(vi2)
	//l1 := leftn<0 ? -1 : (leftd == .OPPOSITE ? leftop.tri_allocation[0] : (leftd == .LEFT ? leftop.tri_allocation[1] : leftop.tri_allocation[3]))
	//l2 := leftn<0 ? -1 : (leftd == .OPPOSITE ? leftop.tri_allocation[3] : (leftd == .LEFT ? leftop.tri_allocation[0] : leftop.tri_allocation[2]))
	//r1 := rightn<0 ? -1 : (rightd == .OPPOSITE ? rightop.tri_allocation[0] : (rightd == .LEFT ? rightop.tri_allocation[1] : rightop.tri_allocation[3]))
	//r2 := rightn<0 ? -1 : (rightd == .OPPOSITE ? rightop.tri_allocation[3] : (rightd == .LEFT ? rightop.tri_allocation[0] : rightop.tri_allocation[2]))
	//o1 := oppositen<0 ? -1 : (opposited == .OPPOSITE ? opop.tri_allocation[0] : (opposited == .LEFT ? opop.tri_allocation[1] : opop.tri_allocation[3]))
	//o2 := oppositen<0 ? -1 : (opposited == .OPPOSITE ? opop.tri_allocation[3] : (opposited == .LEFT ? opop.tri_allocation[0] : opop.tri_allocation[2]))
	l1, l2 := operation_edge_triangles(leftn, leftd)
	r1, r2 := operation_edge_triangles(rightn, rightd)
	o1, o2 := operation_edge_triangles(oppositen, opposited)
	
	if op.type == .SPLIT || op.type == ._SPLIT {
		if op.form&.LEFT   == .LEFT   && vi0<0 do unreachable()
		if op.form&.RIGHT  == .RIGHT  && vi1<0 do unreachable()
		if op.form&.MIDDLE == .MIDDLE && vi2<0 do unreachable()
		left1 := Triangle {
			v0,
			self.left,
			v2,
			o2,
			l1,
			op.tri_allocation[1],
			cbt_child_data(self.cbt_data, 0b10, 2),
			self.cbt_depth+2,
		}
		left2 := Triangle {
			v0,
			v2,
			self.corner,
			op.tri_allocation[2],
			op.tri_allocation[0],
			l2,
			cbt_child_data(self.cbt_data, 0b11, 2),
			self.cbt_depth+2,
		}
		right1 := Triangle {
			v1,
			self.corner,
			v2,
			op.tri_allocation[1],
			r1,
			op.tri_allocation[3],
			cbt_child_data(self.cbt_data, 0b00, 2),
			self.cbt_depth+2,
		}
		right2 := Triangle {
			v1,
			v2,
			self.right,
			o1,
			op.tri_allocation[2],
			r2,
			cbt_child_data(self.cbt_data, 0b01, 2),
			self.cbt_depth+2,
		}
		
		right := Triangle {
			v2,
			self.right,
			self.corner,
			r1,
			o1,
			op.tri_allocation[1],
			cbt_child_data(self.cbt_data, 0b0, 1),
			self.cbt_depth+1,
		}
		left := Triangle {
			v2,
			self.corner,
			self.left,
			l1,
			op.tri_allocation[2],
			o2,
			cbt_child_data(self.cbt_data, 0b1, 1),
			self.cbt_depth+1,
		}
		
		ctx.triangles.data[op.tri_allocation[0]] = left
		ctx.triangles.data[op.tri_allocation[2]] = right
		if op.form&.RIGHT == .RIGHT {
			ctx.triangles.data[op.tri_allocation[2]] = right1
			ctx.triangles.data[op.tri_allocation[3]] = right2
		}
		if op.form&.LEFT == .LEFT {
			ctx.triangles.data[op.tri_allocation[0]] = left1
			ctx.triangles.data[op.tri_allocation[1]] = left2
		}
	} else if op.type == .KEEP {
		self.oppositen = o1
		self.leftn = l1
		self.rightn = r1
	}
}
