package cbt

/*
===TODO===
Attempt pushing updates in parallel via a thread pool
*/


ctx: ^Context
init_context :: proc() {
	reset_context()
	create_planet(RAD, {0, 0, 0})
	// Terrain may already be loaded during a later worker reset.
	if len(ctx.terrain.regions) > 0 do apply_initial_terrain(ctx)
}

create_planet :: proc(radius: f32, origin: [3]f32) -> bool {
	if ctx.origin_count >= u16(len(ctx.origins)) do return false
	origin_index := u8(ctx.origin_count)
	ctx.origin_count += 1
	ctx.origins[origin_index] = {origin, radius, i64(ctx.origin_count) * 1000}

	rad := radius
	v000 := u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{-rad, +rad, -rad}}, 0, origin_index)))
	v001 := u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{-rad, +rad, +rad}}, 0, origin_index)))
	v011 := u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{+rad, +rad, +rad}}, 0, origin_index)))
	v010 := u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{+rad, +rad, -rad}}, 0, origin_index)))
	v100 := u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{-rad, -rad, -rad}}, 0, origin_index)))
	v101 := u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{-rad, -rad, +rad}}, 0, origin_index)))
	v111 := u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{+rad, -rad, +rad}}, 0, origin_index)))
	v110 := u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{+rad, -rad, -rad}}, 0, origin_index)))

	face_centres := [6]u32{
		u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{0, +rad, 0}}, 0, origin_index))),
		u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{0, -rad, 0}}, 0, origin_index))),
		u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{-rad, 0, 0}}, 0, origin_index))),
		u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{+rad, 0, 0}}, 0, origin_index))),
		u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{0, 0, +rad}}, 0, origin_index))),
		u32(tree_insert(&ctx.vertices, random_vert_value({position=origin+{0, 0, -rad}}, 0, origin_index))),
	}
	// The compact render mesh reverses triangle winding when copying to render coordinates.
	// World axes match the renderer: +Y/-Y are top/bottom, +X/-X right/left,
	// and +Z/-Z front/back. These loops are inward-wound; compact_mesh reverses
	// each triangle for outward-facing render indices and normals.
	face_corners := [6][4]u32{
		{v000, v010, v011, v001}, // +Y
		{v100, v101, v111, v110}, // -Y
		{v000, v001, v101, v100}, // -X
		{v010, v110, v111, v011}, // +X
		{v001, v011, v111, v101}, // +Z
		{v000, v100, v110, v010}, // -Z
	}
	triangle_indices: [6][4]i32
	for face in 0..<6 {
		for edge in 0..<4 {
			left := face_corners[face][edge]
			right := face_corners[face][(edge+1)%4]
			triangle := Triangle{
				face_centres[face],
				left,
				right,
				-1,
				-1,
				-1,
				cbt_root_data(origin_index, 0),
				0,
			}
			triangle_indices[face][edge] = i32(tree_insert(&ctx.triangles, triangle))
		}
	}

	// Pair every shared triangle edge in the neighbor slot corresponding to it.
	directions := [3]Direction{.OPPOSITE, .LEFT, .RIGHT}
	for face_a in 0..<6 {
		for edge_a in 0..<4 {
			index_a := triangle_indices[face_a][edge_a]
			tri_a := &ctx.triangles.data[index_a]
			edges_a := [3][2]u32{
				{tri_a.left, tri_a.right},
				{tri_a.corner, tri_a.left},
				{tri_a.corner, tri_a.right},
			}
			for face_b in face_a..<6 {
				start_b := 0
				if face_a == face_b do start_b = edge_a+1
				for edge_b in start_b..<4 {
					index_b := triangle_indices[face_b][edge_b]
					if index_a == index_b do continue
					tri_b := &ctx.triangles.data[index_b]
					edges_b := [3][2]u32{
						{tri_b.left, tri_b.right},
						{tri_b.corner, tri_b.left},
						{tri_b.corner, tri_b.right},
					}
					for slot_a in 0..<3 {
						for slot_b in 0..<3 {
							a0, a1 := edges_a[slot_a][0], edges_a[slot_a][1]
							b0, b1 := edges_b[slot_b][0], edges_b[slot_b][1]
							if !((a0 == b0 && a1 == b1) || (a0 == b1 && a1 == b0)) do continue
							switch directions[slot_a] {
							case .OPPOSITE: tri_a.oppositen = index_b
							case .LEFT:     tri_a.leftn = index_b
							case .RIGHT:    tri_a.rightn = index_b
							case .ERROR:    unreachable()
							}
							switch directions[slot_b] {
							case .OPPOSITE: tri_b.oppositen = index_a
							case .LEFT:     tri_b.leftn = index_a
							case .RIGHT:    tri_b.rightn = index_a
							case .ERROR:    unreachable()
							}
							if slot_a == 0 && slot_b == 0 {
								tri_a.cbt_data = cbt_root_data(origin_index, 0)
								tri_b.cbt_data = cbt_root_data(origin_index, 1)
							}
						}
					}
				}
			}
		}
	}
	return true
}

step_context :: proc() -> bool {
	if ctx.paused do return false
	for _ in 0..<1 {
		create_and_resolve_operations()
	}
	return true
}
