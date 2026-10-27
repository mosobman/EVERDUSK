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

SPLIT_EDGE_PIXELS :f32= 5.0
MERGE_EDGE_PIXELS :f32= SPLIT_EDGE_PIXELS/2.0
SPLIT_AREA_PIXELS :f32= SPLIT_EDGE_PIXELS*SPLIT_EDGE_PIXELS
MERGE_AREA_PIXELS :f32= SPLIT_AREA_PIXELS/2.0
RAD :f32= 6_371_000
CBT_ORIGIN_SHIFT :: 56
CBT_ORIGIN_MASK  :: u64(0xFF) << CBT_ORIGIN_SHIFT
CBT_PATH_MASK    :: (u64(1) << CBT_ORIGIN_SHIFT) - 1

cbt_origin :: proc(data: u64) -> u8 {
	return u8(data >> CBT_ORIGIN_SHIFT)
}

cbt_path :: proc(data: u64) -> u64 {
	return data & CBT_PATH_MASK
}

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

make_context :: proc(levels:=2) {
	ctx.vertices = make_sumreduction_tree(Vertex,levels); ctx.vertices_made = true
	ctx.triangles = make_sumreduction_tree(Triangle,levels); ctx.triangles_made = true
	ctx.operationsTree = make_sumreduction_tree(Operation,levels)
	ctx.operations = ctx.operationsTree.data
	ctx.mesh_vertices = make([]MeshVertex, len(ctx.vertices.data))
	ctx.mesh_indices = make([]u32, len(ctx.triangles.data)*3)

	if ctx.terrain_noise.handle == nil {
		ctx.terrain_noise = fn2.new_node(fn.NewFromEncodedNodeTree(encodedNodeTree))

		/*
		
		// 1. Continent Noise (fBM Fractal) for large-scale landmasses
		continent_source := fn2.new_super_simplex()
		continent_source->set_feature_scale(1000000.0) // Large scale for global continents
		
		continent_noise := fn2.new_fractal_fbm()
		continent_noise->set_source(continent_source)->set_octaves(14)->set_lacunarity(2.0)->set_gain(0.5)
		
		// Scale continent base elevation to -7,000m to +12,000m
		continent_remap := fn2.new_remap()
		continent_remap->set_source(continent_noise)->set_from_min(-1.0)->set_from_max(1.0)->set_to_min(-7000.0)->set_to_max(12000.0)
		
		// 2. Mountain Mask derived from continent noise (restricts mountains to highlands/plateaus)
		mountain_mask := fn2.new_remap()
		mountain_mask->set_source(continent_noise)->set_from_min(0.0)->set_from_max(0.6)->set_to_min(0.0)->set_to_max(1.0)->set_clamp_output(true)
		mountain_mask_scale := fn2.new_multiply()
		mountain_mask_scale->set_lhs3(mountain_mask)->set_rhs2(mountain_mask)

		// 3. Mountain Noise (fBM Ridged) for sharp peaks on top
		mountain_source := fn2.new_super_simplex()
		mountain_source->set_feature_scale(100000.0) // Finer detail scale for mountains
		
		mountain_noise := fn2.new_fractal_ridged()
		mountain_noise->set_source(mountain_source)->set_octaves(8)->set_lacunarity(2.0)->set_gain(0.5)->set_weighted_strength(0.7)
		mountain_scale := fn2.new_multiply()
		mountain_scale->set_lhs3(mountain_noise)->set_rhs2(mountain_noise)
		
		// Scale raw mountain height contribution (0 to 8,000m)
		mountain_remap := fn2.new_remap()
		mountain_remap->set_source(mountain_scale)->set_from_min(0.0)->set_from_max(1.0)->set_to_min(0.0)->set_to_max(6000.0)

		// 4. Multiply mountain height by the continent mask
		masked_mountains := fn2.new_multiply()
		masked_mountains->set_lhs3(mountain_remap)->set_rhs2(mountain_mask_scale)
		
		// 5. Combine Continents and Masked Mountains using an Add node
		add_node := fn2.new_add()
		add_node->set_lhs3(continent_remap)->set_rhs2(masked_mountains)
		
		// 6. Final clamping Remap to guarantee strict +/- 20 km bounds
		final_remap := fn2.new_remap()
		final_remap->set_source(add_node)->set_from_min(-20000.0)->set_from_max(20000.0)->set_to_min(-25000.0)->set_to_max(15000.0)
		
		ctx.terrain_noise = final_remap
		ctx.terrain_noise_source = continent_source // Keep reference for cleanup/tracking
		*/
	}
	
	return
}
destroy_context :: proc() {
	stop_worker(ctx)
	if ctx.vertices_made { destroy_sumreduction_tree(&ctx.vertices); ctx.vertices_made = false }
	if ctx.triangles_made { destroy_sumreduction_tree(&ctx.triangles); ctx.triangles_made = false }
	destroy_sumreduction_tree(&ctx.operationsTree)
	ctx.terrain_noise->destroy()
	//ctx.terrain_noise_source->destroy()
	delete(ctx.mesh_vertices)
	delete(ctx.mesh_indices)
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
	worker_requested_mode: Mode,
	worker_mode_changed: bool,
	worker_reset_requested: bool,
	worker_radius: f32,
	worker_split_edge: f32,
	worker_seed: i64,
	vertex_allocation_indices: []u32,
	vertex_allocation_origins: []u8,
	vertex_allocation_count: int,
	vertex_allocation_written: int,
	vertex_noise_x, vertex_noise_y, vertex_noise_z: []f32,
	terrain_noise_source: fn2.Node,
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
	recvBuf: [64 * 1024]u8,
	try_launch: bool,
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
encodedNodeTree :: "KQkVCSkJDQAO@BCQYAACR0SgwTAMDaxRsAgDtGBAIXCR8CKQAB@BCf8BAAM@CG83MTD8ECwAAgEAEAikJFwkPAAg@BJBgAAUMNHBAszMzM/BAL/BgAEAw@CbAIC7RRQDAECcxgsAQJxGEwBQw8YbAGBqRgQ="
worker_main :: proc(data: rawptr) {
	worker_ctx := (^Context)(data)
	worker_ctx.ipcCtx = fn.EditorIpcSetup(true)
	fn.EditorIpcSetNodeEditorPath(fn.NODE_EDITOR_PATH)
	if worker_ctx.ipcCtx == nil do fmt.eprintfln("WARNING: FastNoise2 IPC setup failed!")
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
		radius, split_edge, seed := worker_ctx.worker_radius, worker_ctx.worker_split_edge, worker_ctx.worker_seed
		worker_ctx.worker_reset_requested = false
		worker_ctx.worker_mode_changed = false
		sync.mutex_unlock(&worker_ctx.worker_mutex)
		if try_launch {
			if !fn.EditorIpcStartNodeEditor(encodedNodeTree, true, true) do fmt.eprintfln("WARNING: FastNoise2 IPC launch failed!")
		}
		if stop do break
		if mode_changed do worker_ctx.mode = requested_mode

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
			// Rebuild from the coarse CBT each worker iteration. Merging is not
			// implemented yet, so this intentionally reconstructs the view-dependent
			// tree from the latest camera snapshot instead of retaining old splits.
			init_context()
			worker_ctx.mesh_dirty = true
			for i in 0..<32 {
				if !create_and_resolve_operations() {
					if i == 0 do worker_ctx.mesh_dirty = false
					break
				}
			}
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
		render_origin := origin.position
		ctx.mesh_vertices[i].colour = calc_mesh_color(position, normal, render_origin, origin.radius)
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
	lat := hlsl.dot_float3(posnor, {0,1,0})
	poles := hlsl.smoothstep(0.85-v/25.0, 0.95+v/25.0, abs(lat))
	south_side := hlsl.smoothstep(-0.1-v1, 0.0, lat)
	north_side := 1.0 - hlsl.smoothstep(0.0, +0.1+v2, lat)
	equat := south_side * north_side
	col.rgb = hlsl.lerp_float3({0.337, 0.490, 0.275}, {0.150, 0.650, 0.150}, c)
	col.rgb = hlsl.lerp_float3(col.rgb, {0.588, 0.294, 0.000}, 1.0-steep)
	col.rgb = hlsl.lerp_float3(col.rgb, {1,1,1}, clamp(snowy+poles, 0.0, 1.0))
	col.rgb = hlsl.lerp_float3(col.rgb, {248, 225, 150}/255, clamp(shore+equat, 0.0, 1.0))
	return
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
}
InvalidOp := Operation{.INVALID,.MIDDLE,{-1,-1,-1},{-1,-1,-1,-1},-1,-1,-1}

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
	mimic_sumreduction_tree(&ctx.triangles, &ctx.operationsTree)
	
	operations_calculate(ctx)	// <- decides subdivision or decimation
	operations_propagate(ctx)	// <- required to prevent cracks
	ctx.vertex_allocation_count = count_vertex_allocations(ctx)
	ctx.vertex_allocation_indices = make([]u32, ctx.vertex_allocation_count, allocator=context.temp_allocator)
	ctx.vertex_allocation_origins = make([]u8, ctx.vertex_allocation_count, allocator=context.temp_allocator)
	ctx.vertex_allocation_written = 0
	operations_allocate(ctx)	// <- provides memory or shares it
	if ctx.vertex_allocation_written != ctx.vertex_allocation_count {
		panic("CBT vertex allocation count did not match allocated vertices")
	}
	operations_resolve(ctx)		// <- coalesces all operations and data
	collect_vertex_noise_positions(ctx)
	return ctx.vertex_allocation_written>0
}
operations_calculate :: proc(ctx: ^Context) {
	if ctx.camera == nil do return
	ctx.frustum = cam.frustum_from_camera(ctx.camera)
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		op := &ctx.operations[i]
		//testInViewFrustum
		//backFaceCulling
		//triangleEdgeLengthLimit +/- some bounds
		//triangleViewAreaLimit +/- some bounds
		op.oppositen = ctx.triangles.data[i].oppositen
		op.leftn = ctx.triangles.data[i].leftn
		op.rightn = ctx.triangles.data[i].rightn
	}
	//sync.atomic_or(&ctx.operations[0].type, .SPLIT)
	
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		op := &ctx.operations[i]
		tri := &ctx.triangles.data[i]
		C := ctx.vertices.data[tri.corner].position
		L := ctx.vertices.data[tri.left].position
		R := ctx.vertices.data[tri.right].position

		if tri.cbt_depth < 8 {
			// sync.atomic_or(&op.type, .SPLIT)
			op.type |= .SPLIT
			continue
		}
		if tri.cbt_depth > 48 {
			// sync.atomic_or(&op.type, .MERGE)
			op.type |= .MERGE
			continue
		}

		points := [3]cam.Camera_Point{
			cam.to_camera_space(&ctx.frustum, C),
			cam.to_camera_space(&ctx.frustum, L),
			cam.to_camera_space(&ctx.frustum, R),
		}
		if cam.is_backfacing(&ctx.frustum, points[0], points[2], points[1]) {
			// sync.atomic_or(&op.type, .MERGE)
			op.type |= .MERGE
		//} else if cam.triangle_far_outside(&ctx.frustum, points) {
		//	sync.atomic_or(&op.type, .MERGE)
		} else {
			visible_points, visible_count, clip_ok := cam.clip_triangle(&ctx.frustum, points)
			if !clip_ok {
				//  sync.atomic_or(&op.type, .KEEP)
				op.type |= .KEEP
				continue
			}
			if visible_count < 3 {
				//  sync.atomic_or(&op.type, .MERGE)
				op.type |= .MERGE
				continue
			}

			//max_edge_pixels := cam.max_projected_edge(&ctx.frustum, points)
			//if max_edge_pixels > SPLIT_EDGE_PIXELS {
			//	sync.atomic_or(&op.type, .SPLIT)
			//	continue
			//}

			visible_area_pixels := cam.projected_area(&ctx.frustum, visible_points[:visible_count])
			if visible_area_pixels > SPLIT_AREA_PIXELS {
				//  sync.atomic_or(&op.type, .SPLIT)
				op.type |= .SPLIT
			//} else if max_edge_pixels <= MERGE_EDGE_PIXELS && visible_area_pixels <= MERGE_AREA_PIXELS {
			} else if visible_area_pixels <= MERGE_AREA_PIXELS {
				//  sync.atomic_or(&op.type, .MERGE)
				op.type |= .MERGE
			} else {
				//  sync.atomic_or(&op.type, .KEEP)
				op.type |= .KEEP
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
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		propagate_op(i32(i))
	}
}
operations_allocate :: proc(ctx: ^Context) {
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		allocate_op(i32(i))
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
collect_vertex_noise_positions :: proc(ctx: ^Context) {
	count := ctx.vertex_allocation_count
	ctx.vertex_noise_x = make([]f32, count, allocator=context.temp_allocator)
	ctx.vertex_noise_y = make([]f32, count, allocator=context.temp_allocator)
	ctx.vertex_noise_z = make([]f32, count, allocator=context.temp_allocator)
	if count == 0 do return
	for i in 0..<count {
		vertex := ctx.vertices.data[ctx.vertex_allocation_indices[i]].position
		origin := ctx.origins[ctx.vertex_allocation_origins[i]]
		relative := linalg.normalize(vertex - origin.position) * origin.radius
		ctx.vertex_noise_x[i] = relative.x
		ctx.vertex_noise_y[i] = relative.y
		ctx.vertex_noise_z[i] = relative.z
	}

	terrain_noise := make([]f32, count, allocator=context.temp_allocator)
	ctx.terrain_noise->gen_array_3d(terrain_noise, ctx.vertex_noise_x, ctx.vertex_noise_y, ctx.vertex_noise_z, int(ctx.seed))

	for i in 0..<count {
		vertex_index := ctx.vertex_allocation_indices[i]
		origin := ctx.origins[ctx.vertex_allocation_origins[i]]
		relative := ctx.vertices.data[vertex_index].position - origin.position
		direction := linalg.normalize(relative)
		height := terrain_noise[i]
		//height *= height * 20.0
		ctx.vertices.data[vertex_index].position = origin.position + direction*(origin.radius+height)
	}
}
operations_resolve :: proc(ctx: ^Context) {
	for I in 0..<ctx.operationsTree.levels[0].slots[0] {
		i := to_index(bin_to_slot(&ctx.operationsTree, I))
		resolve_op(i32(i))
	}
}
check_direction :: proc(index: i32, direction: Direction) -> (other_index: i32=-1, other_direction: Direction=.ERROR) {
	if !(index<0) {
		self := ctx.operations[index]
		switch direction {
		case .ERROR: unreachable()
		case .OPPOSITE: other_index = self.oppositen
		case .LEFT: other_index = self.leftn
		case .RIGHT: other_index = self.rightn
		}
		if !(other_index<0) {
			other := ctx.operations[other_index]
			if other.oppositen   == index do other_direction = .OPPOSITE
			else if other.leftn  == index do other_direction = .LEFT
			else if other.rightn == index do other_direction = .RIGHT
		}
	}
	return
}
check_directiont :: proc(index: i32, direction: Direction) -> (other_index: i32=-1, other_direction: Direction=.ERROR) {
	if !(index<0) {
		self := ctx.triangles.data[index]
		switch direction {
		case .ERROR: unreachable()
		case .OPPOSITE: other_index = self.oppositen
		case .LEFT: other_index = self.leftn
		case .RIGHT: other_index = self.rightn
		}
		if !(other_index<0) {
			other := ctx.triangles.data[other_index]
			if other.oppositen   == index do other_direction = .OPPOSITE
			else if other.leftn  == index do other_direction = .LEFT
			else if other.rightn == index do other_direction = .RIGHT
		}
	}
	return
}


propagate_op :: proc(index: i32) {
	if index<0 do return
	op := &ctx.operations[index]
	tri := &ctx.triangles.data[index]

	if op.type == .SPLIT || op.type == ._SPLIT {
		other_index, other_direction := check_directiont(index, .OPPOSITE)
		if other_index<0 do return
		oop := &ctx.operations[other_index]
		// sync.atomic_or(&oop.type, .SPLIT)
		oop.type |= .SPLIT
		if other_direction == .OPPOSITE do return
		else if other_direction == .LEFT do oop.form |= .LEFT // sync.atomic_or(&oop.form, .LEFT)
		else if other_direction == .RIGHT do oop.form |= .RIGHT // sync.atomic_or(&oop.form, .RIGHT)
		else do unreachable()
		propagate_op(other_index)
	} else if op.type == .KEEP {
		//Oindex, _ := check_direction(index, .OPPOSITE)
		//Lindex, _ := check_direction(index, .LEFT)
		//Rindex, _ := check_direction(index, .RIGHT)
		//oindices := []i32{Oindex, Lindex, Rindex}
		//for oindex in oindices {
		//	if !(oindex<0) {
		//		oop := &ctx.operations[oindex]
		//		if !(oop.type == .SPLIT || oop.type == ._SPLIT || oop.type == .KEEP) {
		//			otri := &ctx.triangles.data[oindex]
		//			if !(otri.cbt_depth != tri.cbt_depth || otri.cbt_data>>1 != tri.cbt_data>>1 || otri.cbt_data&1 == tri.cbt_data&1) {
		//				sync.atomic_or(&oop.type, .KEEP)
		//				propagate_op(oindex)
		//			}
		//		}
		//	}
		//}
	} else if op.type == .MERGE {
		dirA :Direction= tri.cbt_data&1 == 0 ? .RIGHT : .LEFT
		dirB :Direction= tri.cbt_data&1 == 0 ? .LEFT : .RIGHT
		
		pair, pairdir := check_directiont(index, dirA)
		if pairdir != dirB || pair<0 || ctx.operations[pair].type&.SPLIT == .SPLIT do op.type |= .KEEP // sync.atomic_or(&op.type, .KEEP)
		else {
			pairop := &ctx.operations[pair]
			opposite1, oppositedir1 := check_directiont(index, dirB)
			opposite2, oppositedir2 := check_directiont(pair, dirA)
			if (opposite1<0) != (opposite2<0) { 
				//  sync.atomic_or(&op.type, .KEEP)
				//  sync.atomic_or(&pairop.type, .KEEP)
				op.type |= .KEEP
				pairop.type |= .KEEP
			} else if opposite1<0 && opposite2<0 {
				//  sync.atomic_and(&op.type, .SPLIT) // Unsets keep
				//  sync.atomic_and(&pairop.type, .SPLIT)
				op.type &= .SPLIT
				pairop.type &= .SPLIT
			} else if oppositedir1 == dirA && oppositedir2 == dirB {
				oppo1, oppodir1 := check_directiont(opposite1, dirB)
				oppo2, oppodir2 := check_directiont(opposite2, dirA)
				if oppodir1 != dirA || oppodir2 != dirB || oppo1 != opposite2 || oppo2 != opposite1 {
					//  sync.atomic_or(&op.type, .KEEP)
					//  sync.atomic_or(&pairop.type, .KEEP)
					op.type |= .KEEP
					pairop.type |= .KEEP
				} else {
					opop1 := &ctx.operations[opposite1]
					opop2 := &ctx.operations[opposite2]
					if opop1.type&.SPLIT == .SPLIT || opop2.type&.SPLIT == .SPLIT {
						//  sync.atomic_or(&op.type, .KEEP)
						//  sync.atomic_or(&pairop.type, .KEEP)
						op.type |= .KEEP
						pairop.type |= .KEEP
					} else {
						//  sync.atomic_and(&op.type, .SPLIT)
						//  sync.atomic_and(&pairop.type, .SPLIT)
						//  sync.atomic_and(&opop1.type, .SPLIT)
						//  sync.atomic_and(&opop2.type, .SPLIT)
						
						op.type     &= .SPLIT
						pairop.type &= .SPLIT
						opop1.type  &= .SPLIT
						opop2.type  &= .SPLIT
					}
				}
			} else {
				//  sync.atomic_or(&op.type, .KEEP)
				//  sync.atomic_or(&pairop.type, .KEEP)
				op.type |= .KEEP
				pairop.type |= .KEEP
			}
		}
		
		/*
		lindex, ldir := check_direction(index, .LEFT)
		rindex, rdir := check_direction(index, .RIGHT)
		loindex, roindex: i32 = -1, -1
		if !(lindex<0) do loindex, _ = check_direction(lindex, .LEFT)
		if !(rindex<0) do roindex, _ = check_direction(rindex, .RIGHT)

		pair, opposite, oppositepair: i32 = -1, -1, loindex==roindex ? loindex : -1

		if !(lindex<0) {
			ltri := ctx.triangles.data[lindex]
			if cbt_path(tri.cbt_data)>>1 == cbt_path(ltri.cbt_data)>>1 && tri.cbt_depth == ltri.cbt_depth && tri.cbt_data&1 != ltri.cbt_data&1 do pair = lindex
			else if cbt_path(tri.cbt_data)>>2 == cbt_path(ltri.cbt_data)>>2 && tri.cbt_depth == ltri.cbt_depth do opposite = lindex
		}
		if !(rindex<0) {
			rtri := ctx.triangles.data[rindex]
			if cbt_path(tri.cbt_data)>>1 == cbt_path(rtri.cbt_data)>>1 && tri.cbt_depth == rtri.cbt_depth && tri.cbt_data&1 != rtri.cbt_data&1 do pair = rindex
			else if cbt_path(tri.cbt_data)>>2 == cbt_path(rtri.cbt_data)>>2 && tri.cbt_depth == rtri.cbt_depth do opposite = rindex
		}
		if !(pair<0) && ctx.operations[pair].type&.SPLIT != .SPLIT {
			sync.atomic_and(&ctx.operations[pair].type, .SPLIT) // Removes .KEEP but leaves SPLIT
			if !(opposite<0) && !(oppositepair<0) && ctx.operations[opposite].type&.SPLIT != .SPLIT && ctx.operations[oppositepair].type&.SPLIT != .SPLIT {
				sync.atomic_and(&ctx.operations[opposite].type, .SPLIT)
				sync.atomic_and(&ctx.operations[oppositepair].type, .SPLIT)
			}
		} else {
			sync.atomic_or(&op.type, .KEEP)
		}
		*/
	}
}


/*
Ensure that when allocating a split, if the shared edge neighbour is -1, take ownership regardless,
if between a L and R tri, L takes precedence.
*/
allocate_op :: proc(index: i32) {
	if index<0 do return
	op := &ctx.operations[index]
	self := &ctx.triangles.data[index]
	op.vert_allocation = {-1,-1,-1}
	op.tri_allocation = {index,index,index,index}

	if op.type == .SPLIT || op.type == ._SPLIT {
		if op.form&.MIDDLE==.MIDDLE {
			if owns_vertex_allocation(index, .OPPOSITE) {
				vertex_index := to_index(allocate(&ctx.vertices))
				op.vert_allocation[2] = i32(vertex_index)
				record_vertex_allocation(vertex_index, cbt_origin(self.cbt_data))
				left := ctx.vertices.data[self.left]
				right := ctx.vertices.data[self.right]
				middle := split_vert(left, right)
				ctx.vertices.data[op.vert_allocation[2]] = middle
			}
			op.tri_allocation[3] = i32(to_index(allocate(&ctx.triangles)))
			op.tri_allocation[2] = op.tri_allocation[3]
		}
		if op.form&.LEFT==.LEFT {
			if owns_vertex_allocation(index, .LEFT) {
				vertex_index := to_index(allocate(&ctx.vertices))
				op.vert_allocation[0] = i32(vertex_index)
				record_vertex_allocation(vertex_index, cbt_origin(self.cbt_data))
				left := ctx.vertices.data[self.left]
				corner := ctx.vertices.data[self.corner]
				middle := split_vert(left, corner)
				ctx.vertices.data[op.vert_allocation[0]] = middle
			}
			op.tri_allocation[1]  = i32(to_index(allocate(&ctx.triangles)))
		}
		if op.form&.RIGHT==.RIGHT {
			if owns_vertex_allocation(index, .RIGHT) {
				vertex_index := to_index(allocate(&ctx.vertices))
				op.vert_allocation[1] = i32(vertex_index)
				record_vertex_allocation(vertex_index, cbt_origin(self.cbt_data))
				right := ctx.vertices.data[self.right]
				corner := ctx.vertices.data[self.corner]
				middle := split_vert(right, corner)
				ctx.vertices.data[op.vert_allocation[1]] = middle
			}
			op.tri_allocation[2]  = i32(to_index(allocate(&ctx.triangles)))
		}
	} else if op.type == .MERGE {
		/*
		dirA :Direction= self.cbt_data&1 == 0 ? .RIGHT : .LEFT
		dirB :Direction= self.cbt_data&1 == 0 ? .LEFT : .RIGHT
		
		pair, pairdir := check_directiont(index, dirA)
		oppo1, oppodir1 := check_directiont(index, dirB)
		oppo2, oppodir2 := check_directiont(pair, dirA)
		pairop := &ctx.operations[pair]

		if (pairop.type != .MERGE) do sync.atomic_or(&op.type, .KEEP)
		else if !(oppo1<0) && (oppo2<0) {sync.atomic_or(&op.type, .KEEP); sync.atomic_or(&pairop.type, .KEEP); sync.atomic_or(&ctx.operations[oppo1].type, .KEEP)}
		else if (oppo1<0) && !(oppo2<0) {sync.atomic_or(&op.type, .KEEP); sync.atomic_or(&pairop.type, .KEEP); sync.atomic_or(&ctx.operations[oppo2].type, .KEEP)}
		else if !(oppo1<0) && !(oppo2<0) {
			oppo1op := &ctx.operations[oppo1]
			oppo2op := &ctx.operations[oppo2]
			if oppo1op.type != .MERGE || oppo2op.type != .MERGE {sync.atomic_or(&op.type, .KEEP); sync.atomic_or(&pairop.type, .KEEP); sync.atomic_or(&oppo1op.type, .KEEP); sync.atomic_or(&oppo2op.type, .KEEP)}
			else {
				if self.cbt_data&1 == 1 && index < oppo2 {
					op.vert_allocation[0] = i32(ctx.triangles.data[pair].left)
					oppo2op.vert_allocation[0] = i32(ctx.triangles.data[oppo1].left)
					opposite1 := oppo2
					left1 := op.oppositen
					right1 := pairop.oppositen
					opposite2 := index
					left2 := oppo2op.oppositen
					right2 := oppo1op.oppositen
					pairop.tri_allocation[0] = index
					pairop.tri_allocation[1] = index
					pairop.tri_allocation[2] = index
					pairop.tri_allocation[3] = index
					oppo1op.tri_allocation[0] = oppo2
					oppo1op.tri_allocation[1] = oppo2
					oppo1op.tri_allocation[2] = oppo2
					oppo1op.tri_allocation[3] = oppo2
					op.oppositen = opposite1; pairop.oppositen = opposite1
					op.leftn = left1;         pairop.leftn = left1
					op.rightn = right1;       pairop.rightn = right1
					oppo2op.oppositen = opposite2; oppo1op.oppositen = opposite2
					oppo2op.leftn = left2;         oppo1op.leftn = left2
					oppo2op.rightn = right2;       oppo1op.rightn = right2
				}
			}
		} else if (oppo1<0) && (oppo2<0) {
			if self.cbt_data&1 == 1 {
				op.vert_allocation[0] = i32(ctx.triangles.data[pair].left)
				opposite := op.rightn
				left := op.oppositen
				right := pairop.oppositen
				pairop.tri_allocation[0] = index
				pairop.tri_allocation[1] = index
				pairop.tri_allocation[2] = index
				pairop.tri_allocation[3] = index
				op.oppositen = opposite; pairop.oppositen = opposite
				op.leftn = left;         pairop.leftn = left
				op.rightn = right;       pairop.rightn = right
			}
		}
		*/
		/*
		lindex, _ := check_direction(index, .LEFT)
		rindex, _ := check_direction(index, .RIGHT)
		loindex := i32(-1); roindex := i32(-1)
		if !(lindex<0) do loindex,_ = check_direction(lindex, .LEFT)
		if !(rindex<0) do roindex,_ = check_direction(rindex, .RIGHT)

		pair, opposite, oppositepair: i32 = -1, -1, loindex==roindex ? loindex : -1

		if !(lindex<0) {
			ltri := ctx.triangles.data[lindex]
			if cbt_path(self.cbt_data)>>1 == cbt_path(ltri.cbt_data)>>1 && self.cbt_depth == ltri.cbt_depth && self.cbt_data&1 != ltri.cbt_data&1 do pair = lindex
			else if cbt_path(self.cbt_data)>>2 == cbt_path(ltri.cbt_data)>>2 && self.cbt_depth == ltri.cbt_depth do opposite = lindex
		}
		if !(rindex<0) {
			rtri := ctx.triangles.data[rindex]
			if cbt_path(self.cbt_data)>>1 == cbt_path(rtri.cbt_data)>>1 && self.cbt_depth == rtri.cbt_depth && self.cbt_data&1 != rtri.cbt_data&1 do pair = rindex
			else if cbt_path(self.cbt_data)>>2 == cbt_path(rtri.cbt_data)>>2 && self.cbt_depth == rtri.cbt_depth do opposite = rindex
		}

		if self.cbt_data&1 == 1 {
			if pair == lindex do op.vert_allocation[0] = i32(ctx.triangles.data[pair].left)
			else do op.vert_allocation[1] = i32(ctx.triangles.data[pair].right)
			deallocate(&ctx.triangles, from_index(int(pair)))	
			if (opposite<0) || (oppositepair<0) || (cbt_path(self.cbt_data)>>1)&1 == 1{
				deallocate(&ctx.vertices, from_index(int(self.corner)))
			}
		} else {
			op.tri_allocation[0] = pair
			op.tri_allocation[1] = pair
			op.tri_allocation[2] = pair
			op.tri_allocation[3] = pair
		}
		*/
	}
}


resolve_op :: proc(index: i32) {
	if index<0 do return
	op := ctx.operations[index]
	self := &ctx.triangles.data[index]

	oppositen, opposited := check_direction(index, .OPPOSITE)
	leftn, leftd := check_direction(index, .LEFT)
	rightn, rightd := check_direction(index, .RIGHT)
	opop    := (oppositen>=0) ? ctx.operations[oppositen] : InvalidOp
	leftop  := (leftn    >=0) ? ctx.operations[leftn    ] : InvalidOp
	rightop := (rightn   >=0) ? ctx.operations[rightn   ] : InvalidOp
	vi0 := i32(op.vert_allocation[0]<0 ? (leftd     == .OPPOSITE ? leftop.vert_allocation[2]  : (leftd     == .RIGHT ? leftop.vert_allocation[1]  : leftop.vert_allocation[0] )) : op.vert_allocation[0])
	vi1 := i32(op.vert_allocation[1]<0 ? (rightd    == .OPPOSITE ? rightop.vert_allocation[2] : (rightd    == .RIGHT ? rightop.vert_allocation[1] : rightop.vert_allocation[0])) : op.vert_allocation[1])
	vi2 := i32(op.vert_allocation[2]<0 ? (opposited == .OPPOSITE ? opop.vert_allocation[2]    : (opposited == .RIGHT ? opop.vert_allocation[1]    : opop.vert_allocation[0]   )) : op.vert_allocation[2])
	v0 := u32(vi0)
	v1 := u32(vi1)
	v2 := u32(vi2)
	l1 := leftn<0 ? -1 : (leftd == .OPPOSITE ? leftop.tri_allocation[0] : (leftd == .LEFT ? leftop.tri_allocation[1] : leftop.tri_allocation[3]))
	l2 := leftn<0 ? -1 : (leftd == .OPPOSITE ? leftop.tri_allocation[3] : (leftd == .LEFT ? leftop.tri_allocation[0] : leftop.tri_allocation[2]))
	r1 := rightn<0 ? -1 : (rightd == .OPPOSITE ? rightop.tri_allocation[0] : (rightd == .LEFT ? rightop.tri_allocation[1] : rightop.tri_allocation[3]))
	r2 := rightn<0 ? -1 : (rightd == .OPPOSITE ? rightop.tri_allocation[3] : (rightd == .LEFT ? rightop.tri_allocation[0] : rightop.tri_allocation[2]))
	o1 := oppositen<0 ? -1 : (opposited == .OPPOSITE ? opop.tri_allocation[0] : (opposited == .LEFT ? opop.tri_allocation[1] : opop.tri_allocation[3]))
	o2 := oppositen<0 ? -1 : (opposited == .OPPOSITE ? opop.tri_allocation[3] : (opposited == .LEFT ? opop.tri_allocation[0] : opop.tri_allocation[2]))
	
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
	} else if op.type == .MERGE {
		//unimplemented("ApplyMerge")
		self.oppositen = o1
		self.leftn = l1
		self.rightn = r1
		/*
		if self.cbt_data&1 == 1 {
			if !(op.vert_allocation[0]<0) {
				self.corner = self.left
				self.left = self.right
				self.right = v0
				self.oppositen = r1
				oppositen, opposited := check_direction(self.leftn, .OPPOSITE)
				leftn, leftd := check_direction(self.leftn, .LEFT)
				rightn, rightd := check_direction(self.leftn, .RIGHT)
				opop    := (oppositen>=0) ? ctx.operations[oppositen] : InvalidOp
				leftop  := (leftn    >=0) ? ctx.operations[leftn    ] : InvalidOp
				rightop := (rightn   >=0) ? ctx.operations[rightn   ] : InvalidOp
				self.rightn = oppositen<0 ? -1 : (opposited == .OPPOSITE ? opop.tri_allocation[0] : (opposited == .LEFT ? opop.tri_allocation[1] : opop.tri_allocation[3]))
				self.leftn = o1
			} else {
				self.corner = self.right
				self.right = self.left
				self.left = v0
				self.oppositen = l1
				oppositen, opposited := check_direction(self.rightn, .OPPOSITE)
				leftn, leftd := check_direction(self.rightn, .LEFT)
				rightn, rightd := check_direction(self.rightn, .RIGHT)
				opop    := (oppositen>=0) ? ctx.operations[oppositen] : InvalidOp
				leftop  := (leftn    >=0) ? ctx.operations[leftn    ] : InvalidOp
				rightop := (rightn   >=0) ? ctx.operations[rightn   ] : InvalidOp
				self.leftn = oppositen<0 ? -1 : (opposited == .OPPOSITE ? opop.tri_allocation[0] : (opposited == .LEFT ? opop.tri_allocation[1] : opop.tri_allocation[3]))
				self.rightn = o1
			}
			self.cbt_data = cbt_parent_data(self.cbt_data)
			self.cbt_depth -= 1
		}*/
	} else if op.type == .KEEP {
		self.oppositen = o1
		self.leftn = l1
		self.rightn = r1
	}
}
