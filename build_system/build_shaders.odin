#+feature dynamic-literals
package build

import "core:encoding/json"
import "core:strings"
import "core:os"
import "core:log"


COMPILE_GRAPHICS := Rule{
	name = "Compile Slang Graphics Shaders",
	inputs = {
		"src/shaders/graphics/**",
	},
	outputs = {
		"data/Common/shaders/graphics/**",
	},
	action = compile_graphics,
}
COMPILE_COMPUTE := Rule{
	name = "Compile Slang Compute Shaders",
	inputs = {
		"src/shaders/compute/**",
	},
	outputs = {
		"data/Common/shaders/compute/**",
	},
	action = compile_compute,
}

@(private="file")
compile_graphics :: proc(rule: ^Rule) -> (ok: bool) {
	input := os.dir(rule.inputs[0])
	output := os.dir(rule.outputs[0])
	os.remove_all(output)
	os.make_directory_all(output)
	folders, err := os.read_all_directory_by_path(input, allocator=context.allocator)
	if err != nil {
		log.errorf("ERROR({}) : Failed to read graphics shader source: '{}'", err, input)
		return false
	}
	defer os.file_info_slice_delete(folders, allocator=context.allocator)
	for f in folders {
		if f.type == .Directory {
			if strings.has_suffix(f.name, "_") do log.debugf("Skipped hidden folder: '{}'", f.name)
			log.infof("Compiling graphics shader: '{}'", f.name)
			outputdir, _ := os.join_path({output, f.name}, context.allocator); defer delete(outputdir)
			os.make_directory_all(outputdir)
			vert_in,  _ := os.join_path({f.fullpath, "vertex.slang"},   context.allocator); defer delete(vert_in)
			frag_in,  _ := os.join_path({f.fullpath, "fragment.slang"}, context.allocator); defer delete(frag_in)
			vert_out    := slang_compile(vert_in, outputdir, .Vertex);   defer delete(vert_out)
			frag_out    := slang_compile(frag_in, outputdir, .Fragment); defer delete(frag_out)
			shadercross_reflect(vert_out, .Vertex)
			shadercross_reflect(frag_out, .Fragment)
			shadercross_transpile(vert_out, .Vertex, .MSL)
			shadercross_transpile(frag_out, .Fragment, .MSL)
			shadercross_transpile(vert_out, .Vertex, .DXIL)
			shadercross_transpile(frag_out, .Fragment, .DXIL)
		}
	}
	log.info("All graphics shaders compiled successfully!")
	return true
}

@(private="file")
compile_compute :: proc(rule: ^Rule) -> (ok: bool) {
	input := os.dir(rule.inputs[0])
	output := os.dir(rule.outputs[0])
	os.remove_all(output)
	os.make_directory_all(output)
	folders, err := os.read_all_directory_by_path(input, allocator=context.allocator)
	if err != nil {
		log.errorf("ERROR({}) : Failed to read compute shader source: '{}'", err, input)
		return false
	}
	defer os.file_info_slice_delete(folders, allocator=context.allocator)
	for f in folders {
		if f.type == .Regular {
			if strings.has_suffix(f.name, "_") do log.debugf("Skipped hidden file: '{}'", f.name)
			log.infof("Compiling compute shader: '{}'", f.name)
			outputfile := slang_compile(f.fullpath, output, .Compute); defer delete(outputfile)
			shadercross_reflect(outputfile, .Compute)
			shadercross_transpile(outputfile, .Compute, .MSL)
			shadercross_transpile(outputfile, .Compute, .DXIL)
		}
	}
	log.info("All compute shaders compiled successfully!")
	return true
}

slang_compile :: proc(inputfile, outputdir: string, stage: ShaderStage) -> (outputfile: string) {
	outputbase, _ := os.join_filename(os.stem(os.base(inputfile)), "spv", context.allocator); defer delete(outputbase)
	outputfile, _ = os.join_path({outputdir, outputbase}, context.allocator)
	run_cmd("slangc", inputfile,
		"-profile", "glsl_450",
		"-target", "spirv",
		"-stage", Stage[stage],
		"-o", outputfile,
	)
	return
}

ShaderStage :: enum { Compute, Vertex, Fragment }
Stage := map[ShaderStage]string {
	.Compute  = "compute",
	.Vertex   = "vertex",
	.Fragment = "fragment",
}
shadercross_reflect :: proc(inputfile: string, stage: ShaderStage) {
	outputbase, _ := os.join_filename(os.stem(inputfile), "json", context.allocator); defer delete(outputbase)
	outputfile, _ := os.join_path({os.dir(inputfile), outputbase}, context.allocator); defer delete(outputfile)
	run_cmd("./tools/shadercross",
		"-t", Stage[stage],
		"-e", "main",
		inputfile,
		"-o", outputfile
	)
	json_prettify(outputfile)
}

ShaderFormat :: enum { SPIRV, MSL, DXIL }
FormatSuffix := map[ShaderFormat]string {
	.SPIRV = "spv",
	.MSL   = "msl",
	.DXIL  = "dxil",
}
shadercross_transpile :: proc(inputfile: string, stage: ShaderStage, outputformat: ShaderFormat) {
	outputbase, _ := os.join_filename(os.stem(inputfile), FormatSuffix[outputformat], context.allocator); defer delete(outputbase)
	outputfile, _ := os.join_path({os.dir(inputfile), outputbase}, context.allocator); defer delete(outputfile)
	run_cmd("./tools/shadercross",
		"-t", Stage[stage],
		"-e", "main",
		inputfile,
		"-o", outputfile
	)
}

json_prettify :: proc(filepath: string) {
	data, _ := os.read_entire_file_from_path(filepath, context.allocator)
	defer delete(data)
	
	parsed, _ := json.parse(data, .JSON5, true)
	defer json.destroy_value(parsed)

	bytes, _ := json.marshal(parsed, {
		spec = .JSON5,
		pretty = true,
		use_spaces = false,
		spaces = 4,
		sort_maps_by_key = true,
	})
	defer delete(bytes)

	_=os.write_entire_file_from_bytes(filepath, bytes)
}
