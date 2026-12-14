-- Checks the buffer marks and hunk navigation.
local K = require("ai_trail.marks")
local T = require("ai_trail.transcript")

K.setup()
local h = T.parse("tests/fixture.jsonl")[2].hunks[1]
local file = vim.fn.tempname() .. ".lua"
vim.fn.writefile(
	{ "-- header", "local M = {}", "", 'function M.greet() return "hi" end', "return M", "", "x = 1" },
	file
)
h.file = file
vim.cmd.edit(file)
local buf = vim.api.nvim_get_current_buf()

local ns = vim.api.nvim_get_namespaces().ai_trail
local function marks()
	local rows = {}
	for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
		rows[#rows + 1] = { m[2] + 1, m[4].sign_text and vim.trim(m[4].sign_text), m[4].virt_lines ~= nil }
	end
	return rows
end

K.set_scope("test", { h })
check("added line and removal marked", marks(), { { 4, "▍", false }, { 5, "▁", false } })
check("hunk start recorded", vim.b[buf].ai_trail_starts, { 4 })

K.toggle_overlay()
check("overlay shows removed text", marks()[2][3], true)
K.toggle_overlay()

vim.api.nvim_win_set_cursor(0, { 7, 0 })
K.jump(true)
check("next wraps to the first hunk", vim.api.nvim_win_get_cursor(0)[1], 4)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
K.jump(false)
check("previous wraps to the last hunk", vim.api.nvim_win_get_cursor(0)[1], 4)

K.toggle()
check("marks off clears the buffer", marks(), {})
K.toggle()
K.set_scope("other", {})
check("a scope without this file clears it", marks(), {})
vim.fn.delete(file)

-- Runs of marked lines.
check("adjacent lines form one run", K.group({ 5, 3, 4, 9 }), { { start = 3, finish = 5 }, { start = 9, finish = 9 } })
check("repeated lines count once", K.group({ 2, 2 }), { { start = 2, finish = 2 } })
check("no lines, no runs", K.group({}), {})
