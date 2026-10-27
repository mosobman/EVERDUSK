package fn

/*
 * This package aims to recreate the C++ API in Odin using the C API
 */

import "core:fmt"
import fn "shared:fast_noise"
import "core:strings"


VTable :: struct {
	destroy:        proc(node: ^Node),
	set_source:     proc(node: ^Node, source_node: Node)  -> ^Node,
	set_gain:       proc(node: ^Node, constant_gain: f32) -> ^Node,
	set_octaves:    proc(node: ^Node, octaves: i32)       -> ^Node,
	set_lacunarity: proc(node: ^Node, lacunarity: f32)    -> ^Node,
	set_feature_scale: proc(node: ^Node, scale: f32)      -> ^Node,

	set_seed_offset: proc(node: ^Node, seed_offset: i32) -> ^Node,
	set_output_min: proc(node: ^Node, output_min: f32) -> ^Node,
	set_output_max: proc(node: ^Node, output_max: f32) -> ^Node,
	set_weighted_strength: proc(node: ^Node, strength: f32) -> ^Node,

	set_x_scaling: proc(node: ^Node, x_scaling: f32) -> ^Node,
	set_y_scaling: proc(node: ^Node, y_scaling: f32) -> ^Node,
	set_z_scaling: proc(node: ^Node, z_scaling: f32) -> ^Node,
	set_w_scaling: proc(node: ^Node, w_scaling: f32) -> ^Node,
	set_x_offset: proc(node: ^Node, x_scaling: f32) -> ^Node,
	set_y_offset: proc(node: ^Node, y_scaling: f32) -> ^Node,
	set_z_offset: proc(node: ^Node, z_scaling: f32) -> ^Node,
	set_w_offset: proc(node: ^Node, w_scaling: f32) -> ^Node,
	set_x_multiplier: proc(node: ^Node, x_multiplier: f32) -> ^Node,
	set_y_multiplier: proc(node: ^Node, y_multiplier: f32) -> ^Node,
	set_z_multiplier: proc(node: ^Node, z_multiplier: f32) -> ^Node,
	set_w_multiplier: proc(node: ^Node, w_multiplier: f32) -> ^Node,
	set_from_min: proc(node: ^Node, from_min: f32) -> ^Node,
	set_from_max: proc(node: ^Node, from_max: f32) -> ^Node,
	set_to_min: proc(node: ^Node, to_min: f32) -> ^Node,
	set_to_max: proc(node: ^Node, to_max: f32) -> ^Node,
	set_clamp_output: proc(node: ^Node, clamp_output: bool) -> ^Node,
	set_lhs1: proc(node: ^Node, value: f32) -> ^Node,
	set_lhs2: proc(node: ^Node, value: Node) -> ^Node,
	set_lhs3: proc(node: ^Node, value: Node) -> ^Node,
	set_rhs1: proc(node: ^Node, value: f32) -> ^Node,
	set_rhs2: proc(node: ^Node, value: Node) -> ^Node,
	set_smoothness: proc(node: ^Node, smoothness: f32) -> ^Node,
	
	gen_grid_2d:  proc(node: ^Node, noise_out: []f32, x,y:     int, scale: f32, seed: int),
	gen_grid_3d:  proc(node: ^Node, noise_out: []f32, x,y,z:   int, scale: f32, seed: int),
	gen_grid_4d:  proc(node: ^Node, noise_out: []f32, x,y,z,w: int, scale: f32, seed: int),
	
	gen_array_2d:   proc(node: ^Node, noise_out: []f32, x_positions, y_positions:                           []f32, seed: int),
	gen_array_3d:   proc(node: ^Node, noise_out: []f32, x_positions, y_positions, z_positions:              []f32, seed: int),
	gen_array_4d:   proc(node: ^Node, noise_out: []f32, x_positions, y_positions, z_positions, w_positions: []f32, seed: int),

	gen_single_2d:  proc(node: ^Node, x,y:     f32, seed: int) -> f32,
	gen_single_3d:  proc(node: ^Node, x,y,z:   f32, seed: int) -> f32,
	gen_single_4d:  proc(node: ^Node, x,y,z,w: f32, seed: int) -> f32,
}

// Global shared vtable instance to keep the Node instance size minimal
@(private, rodata)
_global_vtable := VTable{
	destroy_node,
	set_source,
	set_gain,
	set_octaves,
	set_lacunarity,
	set_feature_scale,

	set_seed_offset,
	set_output_min,
	set_output_max,
	set_weighted_strength,

	set_x_scaling,
	set_y_scaling,
	set_z_scaling,
	set_w_scaling,
	set_x_offset,
	set_y_offset,
	set_z_offset,
	set_w_offset,
	set_x_multiplier,
	set_y_multiplier,
	set_z_multiplier,
	set_w_multiplier,
	set_from_min,
	set_from_max,
	set_to_min,
	set_to_max,
	set_clamp_output,
	set_lhs1,
	set_lhs2,
	set_lhs3,
	set_rhs1,
	set_rhs2,
	set_smoothness,

	gen_grid_2d,
	gen_grid_3d,
	gen_grid_4d,
	gen_array_2d,
	gen_array_3d,
	gen_array_4d,
	gen_single_2d,
	gen_single_3d,
	gen_single_4d,
}

Node :: struct {
	handle: ^fn.Node,
	using vtable: ^VTable,
}

// Private FastNoise2 helpers using Odin strings
@(private)
find_metadata_id :: proc(name: string) -> i32 {
	count := fn.GetMetadataCount()
	for i in 0..<count {
		if strings.compare(string(fn.GetMetadataName(i)), name) == 0 do return i
	}
	return -1
}

@(private)
find_variable_idx :: proc(metadata_id: i32, name: string, dimension: i32) -> i32 {
	count := fn.GetMetadataVariableCount(metadata_id)

	for i in 0..<count {
		variable_name := string(fn.GetMetadataVariableName(metadata_id, i))
		variable_dim  := fn.GetMetadataVariableDimensionIdx(metadata_id, i)
		if strings.compare(variable_name, name) == 0 && (variable_dim == dimension || dimension == -1) {
			return i
		}
	}

	return -1
}

@(private)
find_lookup_idx :: proc(metadata_id: i32, name: string) -> i32 {
	count := fn.GetMetadataNodeLookupCount(metadata_id)
	for i in 0..<count {
		if strings.compare(string(fn.GetMetadataNodeLookupName(metadata_id, i)), name) == 0 {
			return i
		}
	}
	return -1
}
@(private)
find_hybrid_idx :: proc(metadata_id: i32, name: string, dimension: i32) -> i32 {
	count := fn.GetMetadataHybridCount(metadata_id)
	for i in 0..<count {
		hybrid_name := string(fn.GetMetadataHybridName(metadata_id, i))
		hybrid_dim  := fn.GetMetadataHybridDimensionIdx(metadata_id, i)
		if strings.compare(hybrid_name, name) == 0 && (hybrid_dim == dimension || dimension == -1) {
			return i
		}
	}
	return -1
}

get_node_type_name :: proc(node: ^Node) -> string {
	m_id := fn.GetMetadataID(node.handle)
	return string(fn.GetMetadataName(m_id))
}

get_node_description :: proc(node: ^Node) -> string {
	m_id := fn.GetMetadataID(node.handle)
	return string(fn.GetMetadataDescription(m_id)) 
}

// Constructors linking to the dynamic VTable setup
new_node_metadata :: proc(metadata: string) -> (node: Node) {
	fmt.printf("Creating {} Node ...", metadata)
	node = {
		handle = fn.NewFromMetadata(find_metadata_id(metadata), ~u32(0)),
		vtable = &_global_vtable,
	}
	fmt.println(" Created!")
	return
}
new_node_node :: proc(fnode: ^fn.Node) -> (node: Node) {
	node = {
		handle = fnode,
		vtable = &_global_vtable,
	}
	return
}
new_node :: proc {
	new_node_metadata,
	new_node_node,
}
new_super_simplex     :: proc() -> (node: Node) { return new_node("SuperSimplex")    }
new_fractal_fbm       :: proc() -> (node: Node) { return new_node("FractalFBm")      }
new_fractal_ridged    :: proc() -> (node: Node) { return new_node("FractalRidged")   }
new_domain_axis_scale :: proc() -> (node: Node) { return new_node("DomainAxisScale") }
new_gradient          :: proc() -> (node: Node) { return new_node("Gradient")        }
new_remap             :: proc() -> (node: Node) { return new_node("Remap")           }
new_subtract          :: proc() -> (node: Node) { return new_node("Subtract")        }
new_min_smooth        :: proc() -> (node: Node) { return new_node("MinSmooth")       }
new_multiply          :: proc() -> (node: Node) { return new_node("Multiply")        }
new_add               :: proc() -> (node: Node) { return new_node("Add")             }

destroy_node :: proc(node: ^Node) {
	if node.handle != nil {
		fn.DeleteNodeRef(node.handle)
		node.handle = nil
	}
}


@(private)
get_variable_idx :: proc(node: ^Node, id: string, dimension: i32, loc := #caller_location) -> i32 {
	m_id := fn.GetMetadataID(node.handle)
	idx := find_variable_idx(m_id, id, dimension)
	fmt.ensuref(idx >= 0, "Failed to find variable idx for '{}' dimension {}: {}", id, dimension, idx, loc=loc)
	return idx
}

@(private)
get_lookup_idx :: proc(node: ^Node, id: string, loc := #caller_location) -> i32 {
	m_id := fn.GetMetadataID(node.handle)
	idx := find_lookup_idx(m_id, id)
	fmt.ensuref(idx >= 0, "Failed to find node lookup idx for '{}': {}", id, idx, loc=loc)
	return idx
}

@(private)
get_hybrid_idx :: proc(node: ^Node, id: string, dimension: i32, loc := #caller_location) -> i32 {
	m_id := fn.GetMetadataID(node.handle)
	idx := find_hybrid_idx(m_id, id, dimension)
	fmt.ensuref(idx >= 0, "Failed to find hybrid idx for '{}' dimension {}: {}", id, dimension, idx, loc=loc)
	return idx
}

debug_metadata :: proc(node: ^Node) {
	m_id := fn.GetMetadataID(node.handle)

	fmt.println("NODE:", string(fn.GetMetadataName(m_id)))

	fmt.println("Variables:")
	for i in 0..<fn.GetMetadataVariableCount(m_id) {
		fmt.println("  ", i, ": ", string(fn.GetMetadataVariableName(m_id, i)))
	}

	fmt.println("Node Lookups:")
	for i in 0..<fn.GetMetadataNodeLookupCount(m_id) {
		fmt.println("  ", i, ": ", string(fn.GetMetadataNodeLookupName(m_id, i)))
	}

	fmt.println("Hybrids:")
	for i in 0..<fn.GetMetadataHybridCount(m_id) {
		fmt.println(
			"  ", i,
			": ", string(fn.GetMetadataHybridName(m_id, i)),
			" dim=", fn.GetMetadataHybridDimensionIdx(m_id, i),
		)
	}
}

@(private) set_hybrid_node_lookup :: proc(node: ^Node, id: string, value: Node, loc := #caller_location) -> bool { idx := get_hybrid_idx(node, id, -1, loc=loc); return bool(fn.SetHybridNodeLookup(node.handle, idx, value.handle)) }
@(private) set_hybrid_float :: proc(node: ^Node, id: string, value: f32, dimension: i32=-1, loc := #caller_location) -> bool { idx := get_hybrid_idx(node, id, dimension, loc=loc); return bool(fn.SetHybridFloat(node.handle, idx, value)) }
@(private) set_node_lookup :: proc(node: ^Node, id: string, value: Node, loc := #caller_location) -> bool { idx := get_lookup_idx(node, id, loc=loc); return bool(fn.SetNodeLookup(node.handle, idx, value.handle)) }
@(private) set_variable_float :: proc(node: ^Node, id: string, value: f32, dimension: i32=-1, loc := #caller_location) -> bool { idx := get_variable_idx(node, id, dimension, loc=loc); return bool(fn.SetVariableFloat(node.handle, idx, value)) }
@(private) set_variable_int_enum :: proc(node: ^Node, id: string, value: i32, loc := #caller_location) -> bool { idx := get_variable_idx(node, id, -1, loc=loc); return bool(fn.SetVariableIntEnum(node.handle, idx, value)) }

set_source            :: proc(node: ^Node, source: Node)    -> ^Node { set_node_lookup(node, "Source", source); return node }
set_gain              :: proc(node: ^Node, gain: f32)       -> ^Node { set_hybrid_float(node, "Gain", gain); return node }
set_weighted_strength :: proc(node: ^Node, strength: f32)   -> ^Node { set_hybrid_float(node, "Weighted Strength", strength); return node }
set_octaves           :: proc(node: ^Node, octaves: i32)    -> ^Node { set_variable_int_enum(node, "Octaves", octaves); return node }
set_lacunarity        :: proc(node: ^Node, lacunarity: f32) -> ^Node { set_variable_float(node, "Lacunarity", lacunarity); return node }
set_feature_scale     :: proc(node: ^Node, scale: f32) -> ^Node { set_variable_float(node, "Feature Scale", scale); return node }
set_seed_offset       :: proc(node: ^Node, value: i32) -> ^Node { set_variable_int_enum(node, "Seed Offset", value); return node }
set_output_min        :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Output Min", value); return node }
set_output_max        :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Output Max", value); return node }
set_x_scaling         :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Scaling", value, 0); return node }
set_y_scaling         :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Scaling", value, 1); return node }
set_z_scaling         :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Scaling", value, 2); return node }
set_w_scaling         :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Scaling", value, 3); return node }
set_x_multiplier      :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Multiplier", value, 0); return node }
set_y_multiplier      :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Multiplier", value, 1); return node }
set_z_multiplier      :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Multiplier", value, 2); return node }
set_w_multiplier      :: proc(node: ^Node, value: f32) -> ^Node { set_variable_float(node, "Multiplier", value, 3); return node }
set_x_offset          :: proc(node: ^Node, value: f32) -> ^Node { set_hybrid_float(node, "Offset", value, 0); return node }
set_y_offset          :: proc(node: ^Node, value: f32) -> ^Node { set_hybrid_float(node, "Offset", value, 1); return node }
set_z_offset          :: proc(node: ^Node, value: f32) -> ^Node { set_hybrid_float(node, "Offset", value, 2); return node }
set_w_offset          :: proc(node: ^Node, value: f32) -> ^Node { set_hybrid_float(node, "Offset", value, 3); return node }
set_from_min          :: proc(node: ^Node, value: f32) -> ^Node { set_hybrid_float(node, "From Min", value); return node }
set_from_max          :: proc(node: ^Node, value: f32) -> ^Node { set_hybrid_float(node, "From Max", value); return node }
set_to_min            :: proc(node: ^Node, value: f32) -> ^Node { set_hybrid_float(node, "To Min", value); return node }
set_to_max            :: proc(node: ^Node, value: f32) -> ^Node { set_hybrid_float(node, "To Max", value); return node }
set_clamp_output      :: proc(node: ^Node, clamp_output: bool) -> ^Node { set_variable_int_enum(node, "Clamp Output", clamp_output ? 1 : 0); return node }
set_lhs1              :: proc(node: ^Node, value: f32)  -> ^Node { set_hybrid_float(node, "LHS", value); return node }
set_rhs1              :: proc(node: ^Node, value: f32)  -> ^Node { set_hybrid_float(node, "RHS", value); return node }
set_lhs2              :: proc(node: ^Node, value: Node) -> ^Node { set_hybrid_node_lookup(node, "LHS", value); return node }
set_lhs3              :: proc(node: ^Node, value: Node) -> ^Node { set_node_lookup(node, "LHS", value); return node }
set_rhs2              :: proc(node: ^Node, value: Node) -> ^Node { set_hybrid_node_lookup(node, "RHS", value); return node }
set_smoothness        :: proc(node: ^Node, value: f32)  -> ^Node { set_hybrid_float(node, "Smoothness", value); return node }



gen_grid_2d :: proc(node: ^Node, noise_out: []f32, x,y: int, scale: f32, seed: int) {
	if len(noise_out) < (x * y) do return
	fn.GenUniformGrid2D(node.handle, raw_data(noise_out), 0.0, 0.0, i32(x), i32(y), f32(scale), f32(scale), i32(seed), nil)
}
gen_grid_3d :: proc(node: ^Node, noise_out: []f32, x,y,z: int, scale: f32, seed: int) {
	if len(noise_out) < (x * y * z) do return
	fn.GenUniformGrid3D(node.handle, raw_data(noise_out), 0.0, 0.0, 0.0, i32(x), i32(y), i32(z), f32(scale), f32(scale), f32(scale), i32(seed), nil)
}
gen_grid_4d :: proc(node: ^Node, noise_out: []f32, x,y,z,w: int, scale: f32, seed: int) {
	if len(noise_out) < (x * y * z * w) do return
	fn.GenUniformGrid4D(node.handle, raw_data(noise_out), 0.0, 0.0, 0.0, 0.0, i32(x), i32(y), i32(z), i32(w), f32(scale), f32(scale), f32(scale), f32(scale), i32(seed), nil)
}

gen_array_2d :: proc(node: ^Node, noise_out: []f32, x_positions, y_positions: []f32, seed: int) {
	count := min(len(noise_out), len(x_positions), len(y_positions))
	if count <= 0 do return
	fn.GenPositionArray2D(node.handle, raw_data(noise_out), i32(count), raw_data(x_positions), raw_data(y_positions), 0.0, 0.0, i32(seed), nil)
}
gen_array_3d :: proc(node: ^Node, noise_out: []f32, x_positions, y_positions, z_positions: []f32, seed: int) {
	count := min(len(noise_out), len(x_positions), len(y_positions), len(z_positions))
	if count <= 0 do return
	fn.GenPositionArray3D(node.handle, raw_data(noise_out), i32(count), raw_data(x_positions), raw_data(y_positions), raw_data(z_positions), 0.0, 0.0, 0.0, i32(seed), nil)
}
gen_array_4d :: proc(node: ^Node, noise_out: []f32, x_positions, y_positions, z_positions, w_positions: []f32, seed: int) {
	count := min(len(noise_out), len(x_positions), len(y_positions), len(z_positions), len(w_positions))
	if count <= 0 do return
	fn.GenPositionArray4D(node.handle, raw_data(noise_out), i32(count), raw_data(x_positions), raw_data(y_positions), raw_data(z_positions), raw_data(w_positions), 0.0, 0.0, 0.0, 0.0, i32(seed), nil)
}

gen_single_2d :: proc(node: ^Node, x, y: f32, seed: int) -> f32 {
	return f32(fn.GenSingle2D(node.handle, f32(x), f32(y), i32(seed)))
}
gen_single_3d :: proc(node: ^Node, x, y, z: f32, seed: int) -> f32 {
	return f32(fn.GenSingle3D(node.handle, f32(x), f32(y), f32(z), i32(seed)))
}
gen_single_4d :: proc(node: ^Node, x, y, z, w: f32, seed: int) -> f32 {
	return f32(fn.GenSingle4D(node.handle, f32(x), f32(y), f32(z), f32(w), i32(seed)))
}
