-- Checks the layout of key help.
local Keys = require("ai_trail.keys")

local pairs = { { "]f [f", "prev,next file" }, { "c", "send to Claude" }, { "q", "close" } }
local lines, hls = Keys.render(pairs)
check("one pair per line, caps and text aligned", lines, {
	"  ]f [f  prev,next file",
	"  c      send to Claude",
	"  q      close",
})
check("a cap covers the key and its padding", hls[2], { 2, 1, 8, Keys.CAP })

lines, hls = Keys.render(pairs, 60, "Keybinds to navigate this menu:")
check("intro first, then as many columns as fit", lines, {
	" Keybinds to navigate this menu:",
	"  ]f [f  prev,next file    c      send to Claude",
	"  q      close",
})
check("intro in its own color", hls[1][4], Keys.INTRO)
check("second cap on a line starts after the gap", { hls[3][2], hls[3][3] }, { 26, 33 })

lines = Keys.render({ { "← →", "next box" }, { "q", "quit" } }, 80)
check("wide characters align by display width", lines, { "  ← →  next box    q    quit" })
