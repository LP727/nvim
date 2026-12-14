-- Runs every spec of the plugin.
--
-- Run from the plugin folder: nvim -l tests/run.lua
vim.opt.rtp:prepend(".")

-- The specs run without snacks: notifications go nowhere.
_G.Snacks = { notify = { info = function() end, warn = function() end } }

local failures = 0
function _G.check(name, got, want)
	if not vim.deep_equal(got, want) then
		failures = failures + 1
		print(("FAIL %s\n  got:  %s\n  want: %s"):format(name, vim.inspect(got), vim.inspect(want)))
	end
end

for _, spec in ipairs({ "transcript", "git", "marks", "model", "claude", "tree", "keys", "review" }) do
	dofile("tests/" .. spec .. "_spec.lua")
end

if failures > 0 then
	print(failures .. " failed")
	os.exit(1)
end
print("all passed")
