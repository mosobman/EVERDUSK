package main

import "core:c"
import "core:os"
import "core:fmt"
import "core:strings"
import "base:runtime"
import sdl "vendor:sdl3"
import utils "utils"

main :: proc() {
	utils.ORGANISATION = ORGANISATION
	utils.TITLE = TITLE
	argc := c.int(len(os.args))
	argv := make([]cstring, argc, context.allocator)
	for i in 0..<argc {
		argv[i] = strings.clone_to_cstring(os.args[i], context.allocator)
	}
	ret := c_main(argc, raw_data(argv))
	for i in 0..<argc {
		delete(argv[i])
	}
	delete(argv)
	os.exit(int(ret))
}

c_main :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
	return sdl.RunApp(argc, argv, my_runapp_callback, nil)
}

my_runapp_callback :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
	return sdl.EnterAppMainCallbacks(
		argc, argv,
		AppInit, AppIterate, AppEvent, AppQuit,
	)
}

Fail :: proc "c" (msg: cstring="") -> sdl.AppResult {
	context = runtime.default_context()
	err := sdl.GetError()
	fmt.printfln("SDL ERROR %s : %s", err, msg)
	sdl.LogError(c.int(sdl.LogCategory.CUSTOM), "Error %s : '%s'", err, msg)
	return .FAILURE
}

AppInit :: proc "c" (appstate: ^rawptr, argc: c.int, argv: [^]cstring) -> sdl.AppResult {
	context = runtime.default_context()
	return app_init(cast(^^AppContext)appstate, argc, argv)
}

AppEvent :: proc "c" (appstate: rawptr, event: ^sdl.Event) -> sdl.AppResult {
	context = runtime.default_context()
	return app_event(cast(^AppContext)appstate, event)
}

AppIterate :: proc "c" (appstate: rawptr) -> sdl.AppResult {
	context = runtime.default_context()
	return app_iterate(cast(^AppContext)appstate)
}

AppQuit :: proc "c" (appstate: rawptr, result: sdl.AppResult) {
	context = runtime.default_context()
	app_quit(cast(^AppContext)appstate, result)
}
