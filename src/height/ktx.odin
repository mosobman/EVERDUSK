package height

import "core:encoding/json"
import "core:fmt"
import "core:math/linalg"
import "core:slice"
import ktx "shared:ktx"
import sdl "vendor:sdl3"
import utils "../utils"

// The JSON file is shared by the Colab asset builder and the runtime.
// Region bounds are the core bounds. The outer raster/feather bounds are
// derived by expanding each non-global edge by processing.feather_fraction_per_edge.

Geo_Bounds :: struct {
	west: f32 `json:"west"`,
	south: f32 `json:"south"`,
	east: f32 `json:"east"`,
	north: f32 `json:"north"`,
}

Manifest_Planet :: struct {
	radius_m: f32 `json:"radius_m"`,
	vertical_pivot_m: f32 `json:"vertical_pivot_m"`,
	terrain_vertical_exaggeration: f32 `json:"terrain_vertical_exaggeration"`,
}

Manifest_Processing :: struct {
	feather_fraction_per_edge: f32 `json:"feather_fraction_per_edge"`,
	texture_format: string `json:"texture_format"`,
	sample_bytes: i32 `json:"sample_bytes"`,
}

Manifest_Procedural :: struct {
	enabled: bool `json:"enabled"`,
	amplitude_scale_m: f32 `json:"amplitude_scale_m"`,
}

Manifest_Output :: struct {
	file: string `json:"file"`,
	width: i32 `json:"width"`,
	height: i32 `json:"height"`,
	encoding_min_m: f32 `json:"encoding_min_m"`,
	encoding_max_m: f32 `json:"encoding_max_m"`,
}

Manifest_Region :: struct {
	id: string `json:"id"`,
	parent: string `json:"parent"`,
	kind: string `json:"kind"`,
	name: string `json:"name"`,
	bounds: Geo_Bounds `json:"bounds"`,
	memory_budget_bytes: u64 `json:"memory_budget_bytes"`,
	output: Manifest_Output `json:"output"`,
	vertical_scale: f32 `json:"vertical_scale"`,
	procedural_detail: Manifest_Procedural `json:"procedural_detail"`,
}

Earth_Manifest :: struct {
	schema_version: i32 `json:"schema_version"`,
	planet: Manifest_Planet `json:"planet"`,
	processing: Manifest_Processing `json:"processing"`,
	procedural_detail: Manifest_Procedural `json:"procedural_detail"`,
	regions: []Manifest_Region `json:"regions"`,
}

Height_Region :: struct {
	id: string,
	name: string,
	kind: string,
	parent: i32,

	// bounds is the fully-detailed core. raster_bounds includes its 1% collar.
	bounds: Geo_Bounds,
	raster_bounds: Geo_Bounds,

	width, height: i32,
	encoding_min_m, encoding_max_m: f32,
	vertical_scale: f32,
	memory_budget_bytes: u64,

	texture: ^ktx.Texture2,
	data: []u16, // non-owning view into the libktx-owned image allocation
}

Earth_Terrain :: struct {
	regions: []Height_Region,
	radius_m: f32,
	vertical_pivot_m: f32,
	terrain_vertical_exaggeration: f32,
	feather_fraction_per_edge: f32,
}

PI :: 3.14159265358979323846
DEG_PER_RAD :: 180.0 / PI
RAD_PER_DEG :: PI / 180.0

// Retained public coordinate helpers used by the camera/location UI.
// Coordinate convention: +Y is north, +Z is longitude 0, +X is east.
latlong :: #force_inline proc "contextless" (p: [3]f32) -> (lat, lon: f32) {
	d := linalg.normalize(p)
	lat = linalg.asin(clamp(d.y, -1.0, 1.0))
	lon = linalg.atan2(d.x, d.z)
	return
}

latlong_to_3d :: #force_inline proc "contextless" (lat, lon: f32) -> (p: [3]f32) {
	cos_lat := linalg.cos(lat)
	p = {
		linalg.sin(lon) * cos_lat,
		linalg.sin(lat),
		linalg.cos(lon) * cos_lat,
	}
	return linalg.normalize(p)
}

expand_bounds :: proc(bounds: Geo_Bounds, fraction: f32) -> Geo_Bounds {
	lon_pad := (bounds.east - bounds.west) * fraction
	lat_pad := (bounds.north - bounds.south) * fraction
	return {
		west  = max(-180.0, bounds.west - lon_pad),
		south = max(-90.0,  bounds.south - lat_pad),
		east  = min(180.0,  bounds.east + lon_pad),
		north = min(90.0,   bounds.north + lat_pad),
	}
}

contains :: proc(bounds: Geo_Bounds, latitude_deg, longitude_deg: f32) -> bool {
	return longitude_deg >= bounds.west && longitude_deg <= bounds.east &&
		   latitude_deg >= bounds.south && latitude_deg <= bounds.north
}

smooth01 :: #force_inline proc "contextless" (x: f32) -> f32 {
	t := clamp(x, 0.0, 1.0)
	return t*t*(3.0 - 2.0*t)
}

region_feather_weight :: proc(region: ^Height_Region, latitude_deg, longitude_deg: f32) -> f32 {
	b := region.bounds
	r := region.raster_bounds
	if contains(b, latitude_deg, longitude_deg) do return 1.0

	west_width := b.west - r.west
	east_width := r.east - b.east
	south_width := b.south - r.south
	north_width := r.north - b.north

	west_w :f32= 1.0
	east_w :f32= 1.0
	south_w :f32= 1.0
	north_w :f32= 1.0

	if west_width > 0 do west_w = smooth01((longitude_deg-r.west)/west_width)
	if east_width > 0 do east_w = smooth01((r.east-longitude_deg)/east_width)
	if south_width > 0 do south_w = smooth01((latitude_deg-r.south)/south_width)
	if north_width > 0 do north_w = smooth01((r.north-latitude_deg)/north_width)

	return min(min(west_w, east_w), min(south_w, north_w))
}

sample_region_encoded :: proc(region: ^Height_Region, latitude_deg, longitude_deg: f32) -> f32 {
	// Pixel-centre registration: pixel centres, not image corners, map to samples.
	u := (longitude_deg - region.raster_bounds.west) / (region.raster_bounds.east-region.raster_bounds.west)
	v := (region.raster_bounds.north - latitude_deg) / (region.raster_bounds.north-region.raster_bounds.south)

	fx := u*f32(region.width) - 0.5
	fy := v*f32(region.height) - 0.5
	x0_raw := i32(linalg.floor(fx))
	y0_raw := i32(linalg.floor(fy))
	tx := fx - f32(x0_raw)
	ty := fy - f32(y0_raw)

	x0, x1: i32
	if region.parent < 0 {
		// Global equirectangular longitude wraps at the antimeridian.
		x0 = x0_raw % region.width
		x1 = (x0_raw+1) % region.width
		if x0 < 0 do x0 += region.width
		if x1 < 0 do x1 += region.width
	} else {
		x0 = clamp(x0_raw, 0, region.width-1)
		x1 = clamp(x0_raw+1, 0, region.width-1)
	}
	y0 := clamp(y0_raw, 0, region.height-1)
	y1 := clamp(y0_raw+1, 0, region.height-1)

	i00 := y0*region.width+x0
	i10 := y0*region.width+x1
	i01 := y1*region.width+x0
	i11 := y1*region.width+x1

	h00 := f32(region.data[i00])
	h10 := f32(region.data[i10])
	h01 := f32(region.data[i01])
	h11 := f32(region.data[i11])

	top := linalg.lerp(h00, h10, tx)
	bottom := linalg.lerp(h01, h11, tx)
	encoded := linalg.lerp(top, bottom, ty)
	return region.encoding_min_m + (encoded/65535.0)*(region.encoding_max_m-region.encoding_min_m)
}

sample_dtm_recursive :: proc(terrain: ^Earth_Terrain, region_index: i32, latitude_deg, longitude_deg: f32) -> f32 {
	region := &terrain.regions[region_index]
	child_height := sample_region_encoded(region, latitude_deg, longitude_deg)
	if region.parent < 0 do return child_height

	parent_height := sample_dtm_recursive(terrain, region.parent, latitude_deg, longitude_deg)
	weight := region_feather_weight(region, latitude_deg, longitude_deg)
	return linalg.lerp(parent_height, child_height, weight)
}

find_deepest_dtm :: proc(terrain: ^Earth_Terrain, latitude_deg, longitude_deg: f32) -> i32 {
	selected :i32= -1
	// Manifest order is parent-first. Only descend to a child of the current selection.
	for i in 0..<len(terrain.regions) {
		region := &terrain.regions[i]
		if region.kind == "surface_offset" do continue
		if !contains(region.raster_bounds, latitude_deg, longitude_deg) do continue
		if region.parent < 0 {
			selected = i32(i)
		} else if region.parent == selected {
			selected = i32(i)
		}
	}
	return selected
}

find_surface_region :: proc(terrain: ^Earth_Terrain, latitude_deg, longitude_deg: f32) -> i32 {
	selected :i32= -1
	for i in 0..<len(terrain.regions) {
		region := &terrain.regions[i]
		if region.kind != "surface_offset" do continue
		if contains(region.raster_bounds, latitude_deg, longitude_deg) {
			selected = i32(i)
		}
	}
	return selected
}

// Returns the unexaggerated DTM height, the DTM-relative DSM offset, and the
// DSM feather weight.
sample_terrain :: proc(terrain: ^Earth_Terrain, direction: [3]f32) -> (terrain_m, surface_offset_m, surface_weight: f32) {
	if terrain == nil || len(terrain.regions) == 0 do return

	d := linalg.normalize(direction)
	latitude := linalg.asin(clamp(d.y, -1.0, 1.0))*DEG_PER_RAD
	longitude := linalg.atan2(d.x, d.z)*DEG_PER_RAD

	dtm_index := find_deepest_dtm(terrain, latitude, longitude)
	if dtm_index >= 0 {
		terrain_m = sample_dtm_recursive(terrain, dtm_index, latitude, longitude)
	}

	surface_index := find_surface_region(terrain, latitude, longitude)
	if surface_index >= 0 {
		surface := &terrain.regions[surface_index]
		surface_weight = region_feather_weight(surface, latitude, longitude)
		surface_offset_m = sample_region_encoded(surface, latitude, longitude)*surface.vertical_scale*surface_weight
	}

	return
}

load_earth_terrain :: proc(folder: string) -> (terrain: Earth_Terrain, ok: bool) {
	manifest_ptr, manifest_size := utils.load_asset(folder, "manifest.json")
	if manifest_ptr == nil {
		sdl.Log(fmt.ctprintf("Failed to load manifest.json: {}", folder))
		return {}, false
	}
	defer sdl.free(manifest_ptr)

	manifest_bytes := slice.from_ptr(cast(^u8)manifest_ptr, int(manifest_size))
	manifest: Earth_Manifest
	parse_error := json.unmarshal(manifest_bytes, &manifest, allocator=context.allocator)
	if parse_error != nil {
		sdl.Log(fmt.ctprintf("Failed to parse Earth manifest: {}", parse_error))
		return {}, false
	}
	if manifest.schema_version != 3 || manifest.processing.texture_format != "R16_UNORM" {
		sdl.Log("Unsupported Earth manifest schema or texture format")
		return {}, false
	}

	terrain.radius_m = manifest.planet.radius_m
	terrain.vertical_pivot_m = manifest.planet.vertical_pivot_m
	terrain.terrain_vertical_exaggeration = manifest.planet.terrain_vertical_exaggeration
	terrain.feather_fraction_per_edge = manifest.processing.feather_fraction_per_edge
	terrain.regions = make([]Height_Region, len(manifest.regions), allocator=context.allocator)

	// First populate metadata and derive each raster's 1% feather bounds.
	for i in 0..<len(manifest.regions) {
		source := manifest.regions[i]
		region := &terrain.regions[i]
		region.id = source.id
		region.name = source.name
		region.kind = source.kind
		region.parent = -1
		region.bounds = source.bounds
		region.raster_bounds = source.parent == "" ? source.bounds : expand_bounds(source.bounds, terrain.feather_fraction_per_edge)
		region.width = source.output.width
		region.height = source.output.height
		region.encoding_min_m = source.output.encoding_min_m
		region.encoding_max_m = source.output.encoding_max_m
		region.vertical_scale = source.vertical_scale
		region.memory_budget_bytes = source.memory_budget_bytes

		if region.width <= 0 || region.height <= 0 || region.encoding_max_m <= region.encoding_min_m {
			sdl.Log(fmt.ctprintf("Invalid dimensions or elevation range in region {}", region.id))
			destroy_earth_terrain(&terrain)
			return {}, false
		}
		expected_bytes := u64(region.width)*u64(region.height)*u64(size_of(u16))
		if expected_bytes > region.memory_budget_bytes {
			sdl.Log(fmt.ctprintf("Region {} exceeds its decoded memory budget. {} (%M) > {} %M", region.id, expected_bytes, expected_bytes, region.memory_budget_bytes, region.memory_budget_bytes))
			destroy_earth_terrain(&terrain)
			return {}, false
		}
	}

	// Resolve parent IDs after all regions have been allocated.
	for i in 0..<len(manifest.regions) {
		parent_id := manifest.regions[i].parent
		if parent_id == "" do continue
		found :i32= -1
		for j in 0..<len(manifest.regions) {
			if manifest.regions[j].id == parent_id { found = i32(j); break }
		}
		if found < 0 || found >= i32(i) {
			sdl.Log(fmt.ctprintf("Invalid parent '{}' for region '{}'", parent_id, manifest.regions[i].id))
			destroy_earth_terrain(&terrain)
			return {}, false
		}
		terrain.regions[i].parent = found
	}

	// Load/decompress the KTX2 payloads. Each data slice aliases memory owned by libktx.
	for i in 0..<len(terrain.regions) {
		region := &terrain.regions[i]
		expected_bytes := u64(region.width)*u64(region.height)*u64(size_of(u16))
		asset_path_c := utils.get_base_path_cstring(folder, manifest.regions[i].output.file, allocator=context.allocator)

		result := ktx.Texture2_CreateFromNamedFile(asset_path_c, {}, &region.texture)
		delete(asset_path_c)
		if i32(result) != 0 {
			sdl.Log(fmt.ctprintf("Failed to open terrain KTX2 region '{}': {}", region.id, result))
			destroy_earth_terrain(&terrain)
			return {}, false
		}

		base := cast(^ktx.Texture)region.texture
		result = ktx.Texture_LoadImageData(base, nil, 0)
		if i32(result) != 0 {
			sdl.Log(fmt.ctprintf("Failed to decompress terrain KTX2 region '{}': {}", region.id, result))
			destroy_earth_terrain(&terrain)
			return {}, false
		}

		raw_data := ktx.Texture_GetData(base)
		actual_bytes := ktx.Texture_GetDataSize(base)
		if raw_data == nil || u64(actual_bytes) != expected_bytes {
			sdl.Log(fmt.ctprintf("Terrain KTX2 region '{}' has unexpected payload size. {} (%M) != {} %M", region.id, actual_bytes, actual_bytes, expected_bytes, expected_bytes))
			//destroy_earth_terrain(&terrain)
			//return {}, false
		}
		region.data = slice.from_ptr(cast(^u16)raw_data, int(region.width*region.height))
	}

	ok = len(terrain.regions) > 0 && terrain.regions[0].parent < 0
	if !ok {
		sdl.Log("Earth manifest must start with a root region")
		destroy_earth_terrain(&terrain)
		return {}, false
	}
	return terrain, true
}

destroy_earth_terrain :: proc(terrain: ^Earth_Terrain) {
	if terrain == nil do return
	for &region in terrain.regions {
		if region.texture != nil {
			ktx.Texture_Destroy(cast(^ktx.Texture)region.texture)
			region.texture = nil
			region.data = nil
		}
	}
	if terrain.regions != nil do delete(terrain.regions)
	terrain^ = {}
}
