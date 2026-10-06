#+feature dynamic-literals
package build

import "core:fmt"
import "core:log"


@(private="file")
SVG_PATH :: RESOURCE_PREFIX+COMMON_P+"AppIcon.svg"

@(private="file")
icons := map[string]int{
	GENERATE_ICONS_RULE.outputs[0] = 64,
}

GENERATE_ICONS_RULE := Rule{
	name = "Generate Icons",
	inputs = {
		SVG_PATH,
	},
	outputs = {
		RESOURCE_PREFIX+COMMON_P+"AppIcon.png",
	},
	action = generate_icons,
}

@(private="file")
generate_icons :: proc(rule: ^Rule) -> (ok: bool) {
	input := rule.inputs[0]
	for icon in rule.outputs {
		size := fmt.aprintf("%d", icons[icon])
		defer delete(size)

		// https://github.com/linebender/resvg/releases/tag/v0.47.0
		run_cmd(
			"./tools/resvg.exe",
			"-w", size,
			"-h", size,
			input,
			icon,
		)

		log.debugf("Generated '{}'", icon)
	}

	log.infof("All %d icons generated successfully!", len(icons))
	return true
}
