package cbt

//import "core:sync"
import cam "../camera"

SPLIT_EDGE_PIXELS :f32= 16.0
MERGE_EDGE_PIXELS :f32= SPLIT_EDGE_PIXELS/2.0
SPLIT_AREA_PIXELS :f32= SPLIT_EDGE_PIXELS*SPLIT_EDGE_PIXELS
MERGE_AREA_PIXELS :f32= SPLIT_AREA_PIXELS/2.0
RAD :f32= f32(1<<11)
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
	return
}
destroy_context :: proc() {
	if ctx.vertices_made { destroy_sumreduction_tree(&ctx.vertices); ctx.vertices_made = false }
	if ctx.triangles_made { destroy_sumreduction_tree(&ctx.triangles); ctx.triangles_made = false }
	destroy_sumreduction_tree(&ctx.operationsTree)
}
reset_context :: proc() {
	reset_sumreduction_tree(&ctx.vertices)
	reset_sumreduction_tree(&ctx.triangles)
	reset_sumreduction_tree(&ctx.operationsTree)
	ctx.origin_count = 0
}

Context :: struct {
	vertices:   SumReductionTree(Vertex),
	triangles:  SumReductionTree(Triangle),
	operationsTree: SumReductionTree(Operation),
	operations: []Operation,
	camera: ^cam.Camera,
	frustum: cam.Frustum,
	wireframe: bool,
	mode: Mode,
	seed: i64,
	vertices_made, triangles_made, paused: bool,
	origins: [256]Origin,
	origin_count: u16,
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


create_and_resolve_operations :: proc() {
	mimic_sumreduction_tree(&ctx.triangles, &ctx.operationsTree)
	
	operations_calculate(ctx)	// <- decides subdivision or decimation
	operations_propagate(ctx)	// <- required to prevent cracks
	operations_allocate(ctx)	// <- provides memory or shares it
	operations_resolve(ctx)		// <- coalesces all operations and data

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

		if tri.cbt_depth < 7 {
			// sync.atomic_or(&op.type, .SPLIT)
			op.type |= .SPLIT
			continue
		}
		if tri.cbt_depth > 42 {
			// sync.atomic_or(&op.type, .MERGE)
			op.type |= .MERGE
			continue
		}

		points := [3]cam.Camera_Point{
			cam.to_camera_space(&ctx.frustum, {C.x, C.y, -C.z}),
			cam.to_camera_space(&ctx.frustum, {L.x, L.y, -L.z}),
			cam.to_camera_space(&ctx.frustum, {R.x, R.y, -R.z}),
		}
		if cam.is_backfacing(&ctx.frustum, points[0], points[1], points[2]) {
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
			other_index, other_direction := check_directiont(index, .OPPOSITE)
			if other_index<0 || (other_direction == .OPPOSITE && self.cbt_data&0b1 == 0b1) || other_direction != .OPPOSITE {
				op.vert_allocation[2] = i32(to_index(allocate(&ctx.vertices)))
				left := ctx.vertices.data[self.left]
				right := ctx.vertices.data[self.right]
				middle := split_vert(left, right, self.cbt_depth, cbt_origin(self.cbt_data))
				ctx.vertices.data[op.vert_allocation[2]] = middle
			}
			op.tri_allocation[3] = i32(to_index(allocate(&ctx.triangles)))
			op.tri_allocation[2] = op.tri_allocation[3]
		}
		if op.form&.LEFT==.LEFT {
			other_index, other_direction := check_directiont(index, .LEFT)
			if other_index<0 || (other_direction == .LEFT && index > other_index) {
				op.vert_allocation[0] = i32(to_index(allocate(&ctx.vertices)))
				left := ctx.vertices.data[self.left]
				corner := ctx.vertices.data[self.corner]
				middle := split_vert(left, corner, self.cbt_depth, cbt_origin(self.cbt_data))
				ctx.vertices.data[op.vert_allocation[0]] = middle
			}
			op.tri_allocation[1]  = i32(to_index(allocate(&ctx.triangles)))
		}
		if op.form&.RIGHT==.RIGHT {
			other_index, other_direction := check_directiont(index, .RIGHT)
			if other_index<0 || (other_direction == .RIGHT && index > other_index) { // allocate TODO//BUG MAYBE HERE
				op.vert_allocation[1] = i32(to_index(allocate(&ctx.vertices)))
				right := ctx.vertices.data[self.right]
				corner := ctx.vertices.data[self.corner]
				middle := split_vert(right, corner, self.cbt_depth, cbt_origin(self.cbt_data))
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
