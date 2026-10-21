package build

/**
 * This file builds the project.
 * Call via `odin.exe run build_system` at workspace root.
 * Pre-configure as needed.
**/

import "core:log"
import "core:fmt"
import "core:flags"
import "core:strings"
import "core:os"


opts: Options
build_command: [dynamic]string
rules: [dynamic]Rule

main :: proc() {
	context.logger = log.create_console_logger()
	defer log.destroy_console_logger(context.logger)
	log.infof("=== LAUNCHED ===")

	flags.parse_or_exit(&opts, os.args)
	ensure_filesystem(opts.clean)
	defer ensure_filesystem()

	DIR, err := os.get_executable_directory(context.allocator)
	fmt.ensuref(err==nil, "Failed to retrieve executable directory")
	OUT := os.base(DIR)
	OBJ, errOBJ := os.join_filename(OUT, "o", context.allocator)
	fmt.ensuref(errOBJ == nil, "ERROR({}) : Failed to add '.exe' to {}", errOBJ, OUT)
	EXE: string
	errOUT: os.Error
	switch opts.os {
	case .windows: {
		EXE, errOUT = os.join_filename(OUT, "exe", context.allocator)		
		fmt.ensuref(errOUT == nil, "ERROR({}) : Failed to add '.exe' to {}", errOUT, OUT)
	}
	}
	BUILD_DOUBLE := fmt.aprintf("{}-{}", opts.os, opts.level)
	BUILD_PATH_FINAL    := strings.concatenate({"dist/build/cache/", BUILD_DOUBLE, "/", EXE})
	STAGE_PATH_FINAL    := strings.concatenate({"dist/build/stage/", EXE})
	OUT_FLAG := strings.concatenate({"-out:", BUILD_PATH_FINAL}, context.allocator)
	LEVEL: string
	switch opts.level {
	case .default:    LEVEL = "-o:minimal"
	case .release:    LEVEL = "-o:speed"
	case .production: LEVEL = "-o:aggressive"
	case .smol:       LEVEL = "-o:size"
	}

	build_command = make([dynamic]string)
	append_elems(&build_command,
		"odin",
		"build",
		"src",
		LEVEL,
		OUT_FLAG,
		"-error-pos-style:unix",
	)
	if opts.debug do append_elems(&build_command, "-debug")
	if opts.vet do append_elems(&build_command,
		"-vet",
		"-strict-style",
		"-vet-tabs",
	)

	rules = make([dynamic]Rule)
	append(&rules, Rule{
		name="Build Odin Source",
		inputs={"src/**"},
		outputs={BUILD_PATH_FINAL},
		action=proc(r:^Rule) -> bool {
			os.remove_all(os.dir(r.outputs[0]))
			os.make_directory_all(os.dir(r.outputs[0]))
			run_cmd(..build_command[:])
			return true
		},
	})
	append(&rules, GENERATE_ICONS_RULE)
	append(&rules, COMPILE_GRAPHICS)
	append(&rules, COMPILE_COMPUTE)
	if opts.clean { // Clean rule outputs
		for rule in rules {
			for output in rule.outputs {
				if output[len(output)-1] == '*' {
					os.remove_all(os.dir(output))
					os.make_directory_all(os.dir(output))
				} else {
					os.remove(output)
				}
			}
		}
	}
	build_rules(rules[:])
	clear(&rules)
	
	stage_dir, _ := os.get_absolute_path(os.dir(STAGE_PATH_FINAL), context.allocator); defer delete(stage_dir)
	if opts.run || opts.package_ || opts.install {
		common_dir, _ := os.get_absolute_path(RESOURCE_PREFIX+COMMON_P, context.allocator); defer delete(common_dir)
		build_dir,  _ := os.get_absolute_path(os.dir(BUILD_PATH_FINAL), context.allocator); defer delete(build_dir)
		os.remove_all(stage_dir)
		os.make_directory_all(stage_dir)
		os.copy_directory_all(stage_dir, build_dir)
		os.copy_directory_all(stage_dir, common_dir)
		switch opts.os {
		case .windows: {
			windows_dir, _ := os.get_absolute_path(RESOURCE_PREFIX+WINDOWS_P, context.allocator); defer delete(windows_dir)
			os.copy_directory_all(stage_dir, windows_dir)
		}
		}
	}
	exe, _ := strings.to_lower(EXE); defer delete(exe)
	if opts.package_ || opts.install {
		switch opts.os {
		case .windows: log.error("Haven't implemented packaging on Windows!!!")
		}
	}
	if opts.install {
		switch opts.os {
		case .windows: log.error("Haven't implemented installing on Windows!!!")
		}
	}
	if opts.run {
		switch opts.os {
		case .windows: run_cmd(STAGE_PATH_FINAL, cwd=stage_dir)
		}
	}
	
	log.infof("=== COMPLETED ===")
}

osensure :: proc(err: os.Error, msg: string, loc := #caller_location) {
	fmt.ensuref(err == nil, "{}: {}", msg, err, loc=loc)
}

ensure_filesystem :: proc(clean: bool=false) {
	if clean {
		log.infof("Cleaning filesystem...")
		os.remove_all("dist/build/cache")
		os.remove_all("dist/build/stage")
		os.remove_all("dist/packages/cache")
		os.remove_all("dist/packages/dist")
	}
	os.make_directory_all("dist/build/cache")
	os.make_directory_all("dist/build/stage")
	os.make_directory_all("dist/packages/cache")
	os.make_directory_all("dist/packages/dist")
	empty("dist/build/cache/.keep")
	empty("dist/build/stage/.keep")
	empty("dist/packages/cache/.keep")
	empty("dist/packages/dist/.keep")
}

empty :: proc(path: string) {
	f, _ := os.create(path)
	os.close(f)
}
