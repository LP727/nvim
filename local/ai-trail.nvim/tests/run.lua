-- Runs every spec of the plugin.
--
-- Run from the plugin folder:
-- nvim --headless --clean -c "luafile tests/run.lua"
--
-- The specs open windows, so they need a screen: nvim -l has none, and it
-- crashes opening the review tab on a wide grid.
vim.opt.rtp:prepend(".")
vim.o.lines, vim.o.columns = 60, 200

local function say(text) io.stdout:write(text .. "\n") end

-- The specs run without snacks: notifications go nowhere.
_G.Snacks = { notify = { info = function() end, warn = function() end } }

local failures = 0
function _G.check(name, got, want)
	if not vim.deep_equal(got, want) then
		failures = failures + 1
		say(("FAIL %s\n  got:  %s\n  want: %s"):format(name, vim.inspect(got), vim.inspect(want)))
	end
end

for _, spec in ipairs({ "transcript", "git", "marks", "model", "claude", "tree", "keys", "review", "spots" }) do
	dofile("tests/" .. spec .. "_spec.lua")
end

if failures > 0 then
	say(failures .. " failed")
	os.exit(1)
end
say("all passed")
os.exit(0)
