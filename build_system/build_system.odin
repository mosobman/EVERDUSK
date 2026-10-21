package build

import "core:os"
import "core:log"
import "core:time"
import "core:strings"
import "base:runtime"


COMMON_P        :: "Common/"
WINDOWS_P       :: "Windows/"

RESOURCE_PREFIX :: "data/"

Options :: struct {
	os:        OperatingSystem  `args:"pos=0,required"     usage:"windows"`,
	level:     CompilerLevel    `args:"pos=1,required"     usage:"default/release/production/smol"`,
	debug:     bool             `args:"pos=3"              usage:"Apply -debug flag"`,
	vet:       bool             `args:"pos=4"              usage:"Apply -vet flags if possible"`,
	package_:  bool             `args:"pos=5,name=package" usage:"Package stage into releases"`,
	install:   bool             `args:"pos=6"              usage:"Install a release"`,
	run:       bool             `args:"pos=7"              usage:"Copy build to stage and run"`,
	clean:     bool             `args:"pos=8"              usage:"Clean filesystem before completion"`,
}
OperatingSystem :: enum { windows }
CompilerLevel   :: enum { default, release, production, smol }

RuleProc :: #type proc(rule: ^Rule) -> (ok: bool)
Rule :: struct {
	name: string,
	inputs, outputs: []string,
	action: RuleProc,
}

WildcardKind :: enum { None, Top, Recursive }
parse_wildcard :: proc(path: string) -> (kind: WildcardKind, base: string) {
	if strings.has_suffix(path, "/**") {
		return .Recursive, strings.trim_suffix(path, "/**")
	}
	if strings.has_suffix(path, "/*") {
		return .Top, strings.trim_suffix(path, "/*")
	}
	return .None, path
}

ModTime :: enum { Latest, Oldest }
path_modification_time_extreme :: proc(path: string, modtime_opt: ModTime) -> (modtime: time.Time, ok: bool) {
	kind, base := parse_wildcard(path)
	switch kind {
	case .None:
		modification_time, err := os.modification_time_by_path(base)
		if err != nil {
			return {}, false
		}
		return modification_time, true
	case .Top:
		dir, err := os.open(base)
		if err != nil {
			return {}, false
		}
		defer os.close(dir)
		entries, err1 := os.read_all_directory(dir, context.allocator)
		if err1 != nil {
			return {}, false
		}
		defer os.file_info_slice_delete(entries, context.allocator)
		found := false
		for entry in entries {
			if entry.type == .Directory do continue
			if modtime_opt == .Latest {
				if !found || time.diff(modtime, entry.modification_time) > 0 {
					modtime = entry.modification_time
					found = true
				}
			} else { // .Oldest
				if !found || time.diff(entry.modification_time, modtime) > 0 {
					modtime = entry.modification_time
					found = true
				}
			}
		}
		return modtime, found
	case .Recursive:
		if !os.is_directory(base) {
			return {}, false
		}
		walker := os.walker_create(base)
		defer os.walker_destroy(&walker)
		found := false
		for info in os.walker_walk(&walker) {
			if info.type == .Directory do continue
			if modtime_opt == .Latest {
				if !found || time.diff(modtime, info.modification_time) > 0 {
					modtime = info.modification_time
					found = true
				}
			} else { // .Oldest
				if !found || time.diff(info.modification_time, modtime) > 0 {
					modtime = info.modification_time
					found = true
				}
			}
		}
		if _, err := os.walker_error(&walker); err != nil {
			return {}, false
		}
		return modtime, found
	}
	return {}, false
}


rule_is_stale :: proc(rule: ^Rule) -> (stale: bool) {
	latest_input: time.Time
	for input in rule.inputs {
		modification_time, ok := path_modification_time_extreme(input, .Latest)
		if !ok {
			log.warnf("WARN : Failed to get latest modification time for input '{}'", input)
			return true
		}
		if time.diff(latest_input, modification_time) > 0 {
			latest_input = modification_time
		}
	}

	oldest_output: time.Time
	first_output := true

	for output in rule.outputs {
		modification_time, ok := path_modification_time_extreme(output, .Oldest)
		if !ok {
			return true
		}
		if first_output || time.diff(modification_time, oldest_output) > 0 {
			oldest_output = modification_time
			first_output = false
		}
	}

	if first_output do return true

	return time.diff(oldest_output, latest_input) > 0
}

build_rules :: proc(rules: []Rule) {
	for &rule in rules {
		if rule_is_stale(&rule) {
			log.infof("Building '{}'", rule.name)
			
			ok := rule.action(&rule)
			if !ok {
				log.errorf("Error occured while running rule: '{}'", rule.name)
			}
		} else {
			log.infof("Up to date '{}'", rule.name)
		}
	}
}


run_cmd :: proc(cmd: ..string, cwd: string="") {
	log.infof("Running...\n{}", cmd)
	process, err1 := os.process_start({
		command = cmd,
		stdin  = os.stdin,
		stdout = os.stdout,
		stderr = os.stderr,
		working_dir = cwd,
	})
	if err1 != nil {
		log.errorf("Error executing process '{}': {}", strings.join(cmd, " "), err1)
		os.exit(1)
	}
	state, err2 := os.process_wait(process)
	if err2 != nil {
		log.errorf("Error waiting for process '{}': {}", strings.join(cmd, " "), err2)
		os.exit(1)
	}
	if state.exit_code != 0 {
		log.errorf("Process exited with non-zero code {}: {}", state.exit_code, strings.join(cmd, " "))
		os.exit(state.exit_code)
	}
}
