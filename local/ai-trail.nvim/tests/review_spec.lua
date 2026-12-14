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
local floats = vim.tbl_filter(
	function(w) return vim.api.nvim_win_get_config(w).relative ~= "" end,
	vim.api.nvim_tabpage_list_wins(0)
)
local function title(w) return vim.api.nvim_win_get_config(w).title[1][1] end
local by = {}
for _, w in ipairs(floats) do
	if vim.api.nvim_win_get_config(w).title then
		by[title(w)] = w
	end
end
check("selector opens the banner and four boxes", #floats, 5)
local banner
for _, w in ipairs(floats) do
	if vim.api.nvim_win_get_config(w).title == nil then
		banner = w
	end
end
check(
	"the banner spells AI-TRAIL",
	lines_of(banner)[1],
	" █████╗ ██╗      ████████╗██████╗  █████╗ ██╗██╗"
)
floats = { by[" Keybindings "], by[" Files (1) "], by[" Commits "], by[" Prompts "] }
check("help, files, commits and prompts boxes", #floats, 4)
check(
	"help box holds the instructions",
	vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(floats[1]), 0, 1, false)[1],
	" Keybinds to navigate this menu:"
)
check("commits box is blue", vim.wo[floats[3]].winhighlight:find("AiTrailCommits", 1, true) ~= nil, true)
check("keybindings box is yellow", vim.wo[floats[1]].winhighlight:find("AiTrailKeys", 1, true) ~= nil, true)
check("prompts box is orange", vim.wo[floats[4]].winhighlight:find("AiTrailPrompts", 1, true) ~= nil, true)
check("cursor starts in the commits box", vim.api.nvim_get_current_win(), floats[3])
check("files box lists the hovered commit's files", lines_of(floats[2]), { "hello.lua (2)" })
check("top box lists the commit", lines_of(floats[3])[1]:match("^c1 ") ~= nil, true)

keys("<Right>")
check("right moves to the prompts box", vim.api.nvim_get_current_win(), floats[4])
keys("<Left>")
check("left moves back", vim.api.nvim_get_current_win(), floats[3])

-- Enter on the commit lists its two prompts; r, j, Enter takes both.
keys("<CR>")
local second = vim.api.nvim_get_current_win()
check("second step lists the prompts", #lines_of(second), 2)
keys("rj")
-- Headless nvim fires CursorMoved only on redraw, so it is fired here.
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
check("r marks a range", #vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().ai_trail_select, 0, -1, {}), 2)
keys("<CR>")
check("the range opens the review tab", R.state ~= nil, true)
check("one file in the review", R.state.files, { file })
check(
	"header names the file and its rank",
	R.winbar():find("hello.lua", 1, true) ~= nil
		and R.winbar():find("1/1", 1, true) ~= nil
		and not R.winbar():find("]f", 1, true),
	true
)
check("marks are on", K.enabled and K.overlay, true)
local tree_win = R.state.tree_win
check("the tree lists the file with its counts", lines_of(tree_win), { "  hello.lua  +4 -1" })
check("a click opens a file", vim.fn.maparg("<LeftRelease>", "n", false, true).buffer, nil)
local keys_win = R.state.keys_win
check("a Keybindings box sits above the file", vim.api.nvim_win_get_config(keys_win).title[1][1], " Keybindings ")
check("the box is yellow", vim.wo[keys_win].winhighlight:find("AiTrailKeys", 1, true) ~= nil, true)
check("the box rests on the strip above the editor", vim.api.nvim_win_get_config(keys_win).win, R.state.strip)
check("the box holds every key, quit included", table.concat(lines_of(keys_win), " "):find("q%s+close") ~= nil, true)
local key_ns = vim.api.nvim_get_namespaces().ai_trail_keys
check("the five keys are colored", #vim.api.nvim_buf_get_extmarks(R.state.keys_buf, key_ns, 0, -1, {}), 5)
vim.api.nvim_set_current_win(tree_win)
check("the tree maps a click", vim.fn.maparg("<LeftRelease>", "n", false, true).buffer, 1)
vim.api.nvim_set_current_win(R.state.editor)
local buf = vim.api.nvim_get_current_buf()
check("hunks placed", #K.placed[buf] > 0, true)
check("cursor on the first hunk", vim.fn.line("."), K.placed[buf][1].start)

local hint_ns = vim.api.nvim_get_namespaces().ai_trail_review
check("the hunk shows the Claude hint", #vim.api.nvim_buf_get_extmarks(buf, hint_ns, 0, -1, {}), 1)

keys("o")
check("o turns the marks off", K.enabled, false)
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

-- A repository without AI edits shows its plain history and no prompts.
local bare = vim.tbl_extend("force", {}, hunks[2])
bare.prompt = nil
local plain = { short = "p1", subject = "plain", time = 0, hunks = { bare } }
local gmodel = Model.build_git({ plain }, {})
gmodel.root = root
R.select(gmodel)
local boxes = {}
for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
	local c = vim.api.nvim_win_get_config(w)
	if c.title then
		boxes[c.title[1][1]] = w
	end
end
check("the prompts box is empty", lines_of(boxes[" Prompts "]), { "" })
check("the commit line has no prompt count", lines_of(boxes[" Commits "])[1]:find("prompt", 1, true), nil)
keys("<CR>")
check("a commit opens the review at once", R.state ~= nil and #R.state.hunks, 1)
R.close()

-- ]e stops at each run of marked lines, then moves on to the next file.
local function two_runs(name)
	local path = root .. "/" .. name
	vim.fn.writefile({ "alpha line", "keep", "beta line" }, path)
	return {
		file = path,
		old_start = 0,
		old_lines = 0,
		new_start = 1,
		new_lines = 3,
		lines = { "+alpha line", " keep", "+beta line" },
	}
end
local ha, hb = two_runs("a.txt"), two_runs("b.txt")
local nav = Model.build_git({ { short = "n1", subject = "nav", time = 0, hunks = { ha, hb } } }, {})
nav.root = root
R.review(nav, nav.hunks, "nav")
check("first file opens on its first run", { vim.fn.expand("%:t"), vim.fn.line(".") }, { "a.txt", 1 })
keys("]e")
check("]e stops at the second run of one edit", { vim.fn.expand("%:t"), vim.fn.line(".") }, { "a.txt", 3 })
keys("]e")
check("]e past the last run opens the next file", { vim.fn.expand("%:t"), vim.fn.line(".") }, { "b.txt", 1 })
keys("[e")
check(
	"[e before the first run opens the previous file at its last",
	{ vim.fn.expand("%:t"), vim.fn.line(".") },
	{ "a.txt", 3 }
)
check("the Claude hint sits on the run under the cursor", vim.api.nvim_buf_get_extmarks(0, hint_ns, 0, -1, {})[1][2], 2)
R.close()

-- A range skips the second step and takes every item of the other side.
local ca = { short = "ca", subject = "first", time = 0, hunks = { hunks[1] } }
local cb = { short = "cb", subject = "second", time = 1, hunks = { hunks[2] } }
local two = Model.build({ cb, ca }, { [hunks[1]] = ca, [hunks[2]] = cb }, hunks, function() return true end)
two.root = root
R.select(two)
keys("rj<CR>")
check("a range of commits opens the review at once", R.state ~= nil and #R.state.hunks, 2)
R.close()

-- A file this checkout no longer has opens as of its newest commit.
local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. "/sub", "p")
vim.fn.writefile({ "int a_value;", "int b_value;" }, repo .. "/sub/old.c")
local function git(...)
	vim.system(vim.list_extend({ "git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@t" }, { ... })):wait()
end
git("init", "-q")
git("add", ".")
git("commit", "-q", "-m", "add")
git("rm", "-q", "sub/old.c")
git("commit", "-q", "-m", "remove")
local G = require("ai_trail.git")
local hist = Model.build_git(G.history(repo), G.working(repo))
hist.root = repo
R.review(hist, Model.hunks(hist, nil, nil), "history")
check(
	"the removed file shows its last content",
	vim.api.nvim_buf_get_lines(0, 0, -1, false),
	{ "int a_value;", "int b_value;" }
)
check("the view is read-only", vim.bo.modifiable, false)
check("the header says the file was removed", R.winbar():find("%#Comment#removed, shown as of", 1, true) ~= nil, true)
check("the header has no doubled percent signs", R.winbar():find("%%", 1, true), nil)
check("the tree says the file was removed", lines_of(R.state.tree_win)[2]:find("removed", 1, true) ~= nil, true)
check("its hunks are marked", #K.placed[vim.api.nvim_get_current_buf()] > 0, true)
local shown = vim.api.nvim_get_current_buf()
R.close()
check("closing wipes the removed file's buffer", vim.api.nvim_buf_is_valid(shown), false)
vim.fn.delete(repo, "rf")
vim.fn.delete(root, "rf")
