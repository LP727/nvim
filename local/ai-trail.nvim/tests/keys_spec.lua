-- Checks the layout of key help.
local Keys = require("ai_trail.keys")

local pairs = { { "]f [f", "prev,next file" }, { "c", "send to Claude" }, { "q", "close" } }
local lines, hls = Keys.render(pairs)
check("one pair per line", lines, { " ]f [f: prev,next file", " c: send to Claude", " q: close" })
check("key highlight covers the key", hls[1], { 1, 1, 6 })
lines, hls = Keys.render(pairs, 45)
check("pairs share lines up to the width", lines, { " ]f [f: prev,next file   c: send to Claude", " q: close" })
check("the second key on a line", hls[2], { 1, 25, 26 })
check("a wrapped key starts the next line", hls[3], { 2, 1, 2 })
