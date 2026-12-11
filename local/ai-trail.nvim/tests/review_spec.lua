-- Drives the review flow: selector, range, review tab, hint, question.
local T = require("ai_trail.transcript")
local Model = require("ai_trail.model")
local R = require("ai_trail.review")
local K = require("ai_trail.marks")
local Claude = require("ai_trail.claude")

local function keys(k) vim.api.nvim_feedkeys(vim.keycode(k), "x", false) end
local function lines_of(win) return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false) end

Claude.active = function() return {} end
K.setup()

local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
local file = root .. "/hello.lua"
vim.fn.writefile({ "local M = {}", 'function M.greet() return "hi" end', "return M" }, file)
local prompts = T.parse("tests/fixture.jsonl")
local hunks = {}
for _, p in ipairs(prompts) do
	p.session = { id = "s1", title = "Fixture session" }
	for _, h in ipairs(p.hunks) do
		h.file = file
		hunks[#hunks + 1] = h
	end
end
local c1 = { short = "c1", subject = "first", time = 0, hunks = hunks }
local map = {}
for _, h in ipairs(hunks) do
	map[h] = c1
end
local model = Model.build({ c1 }, map, hunks, function() return true end)
model.root = root

R.select(model)
local wins = vim.api.nvim_tabpage_list_wins(0)
check(
	"selector opens two boxes",
	#vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= "" end, wins),
	2
)
check("top box lists the commit", lines_of(vim.api.nvim_get_current_win())[1]:match("^c1 ") ~= nil, true)

-- Enter on the commit lists its two prompts; a range of both opens the review.
keys("<CR>")
local second = vim.api.nvim_get_current_win()
check("second step lists the prompts", #lines_of(second), 2)
keys("Vj<CR>")
check("the range opens the review tab", R.state ~= nil, true)
check("one file in the review", R.state.files, { file })
check(
	"header names the file and its rank",
	R.winbar():find("hello.lua", 1, true) ~= nil and R.winbar():find("1/1", 1, true) ~= nil,
	true
)
check("marks are on", K.enabled and K.overlay, true)
local buf = vim.api.nvim_get_current_buf()
check("hunks placed", #K.placed[buf] > 0, true)
check("cursor on the first hunk", vim.fn.line("."), K.placed[buf][1].start)

local hint_ns = vim.api.nvim_get_namespaces().ai_trail_review
check("the hunk shows the Claude hint", #vim.api.nvim_buf_get_extmarks(buf, hint_ns, 0, -1, {}), 1)

keys("o")
check("o turns the marks off", K.enabled, false)
check("the header says so", R.winbar():find("marks off", 1, true) ~= nil, true)
keys("o")

vim.api.nvim_win_set_cursor(0, { K.placed[buf][1].start, 0 })
keys("c")
local float = vim.api.nvim_get_current_win()
vim.cmd("stopinsert")
check("c opens the question", lines_of(float)[1], "About this hunk:")
check(
	"the question goes to a new session",
	vim.api.nvim_win_get_config(float).title[1][1]:find("a new session", 1, true) ~= nil,
	true
)
vim.api.nvim_win_close(float, true)

vim.api.nvim_set_current_win(R.state.editor)
keys("q")
check("q closes the review", R.state, nil)
check("closing turns the marks off", K.enabled, false)
check("closing removes the keys", vim.fn.maparg("c", "n", false, true).buffer, nil)
vim.fn.delete(root, "rf")
