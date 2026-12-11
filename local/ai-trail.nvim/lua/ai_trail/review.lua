-- The review flow: pick commits or prompts, then review their hunks.
--
-- The selector shows commits over prompts. Picking from one side lists the
-- matching items of the other side, unless only one matches. The review
-- tab then lists the files on the left and opens them on the right, with
-- the AI hunks marked.
local T = require("ai_trail.transcript")
local Model = require("ai_trail.model")
local K = require("ai_trail.marks")
local Claude = require("ai_trail.claude")

local M = {}

local ns = vim.api.nvim_create_namespace("ai_trail_review")

local HELP = " Enter one   V then Enter range   a all   Tab other box   q close "

-- The open review tab, or nil.
M.state = nil

local function rel(file, root)
	if root and file:sub(1, #root + 1) == root .. "/" then
		file = file:sub(#root + 2)
	end
	return file:match("^%.claude/worktrees/[^/]+/(.+)$") or file
end

local function plural(n, word) return ("%d %s%s"):format(n, word, n == 1 and "" or "s") end

local function commit_line(model, c)
	local prompts = Model.prompts_of(model, { c })
	local when = c.time and os.date("%m-%d %H:%M", c.time) or "           "
	return ("%-8s %s  %-10s %-9s %s"):format(
		c.short,
		when,
		plural(#prompts, "prompt"),
		plural(#Model.hunks(model, { c }, nil), "hunk"),
		c.subject
	)
end

local function prompt_line(model, p, commits)
	local shas = {}
	for _, c in ipairs(Model.commits_of(model, { p })) do
		shas[#shas + 1] = c.short
	end
	return ("%3d %s  %-9s %-17s %s   [%s]"):format(
		p.idx,
		T.local_time(p.time),
		plural(Model.count(model, p, commits), "hunk"),
		table.concat(shas, ",", 1, math.min(#shas, 2)) .. (#shas > 2 and "+" or ""),
		T.summary(p.text),
		p.session and p.session.title or "?"
	)
end

-- Opens a scratch list in a float.
local function list_win(lines, cfg)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].bufhidden = "wipe"
	local win = vim.api.nvim_open_win(buf, cfg.enter, {
		relative = "editor",
		row = cfg.row,
		col = cfg.col,
		width = cfg.width,
		height = cfg.height,
		border = "rounded",
		style = "minimal",
		title = cfg.title,
		footer = cfg.footer,
		footer_pos = cfg.footer and "center" or nil,
	})
	vim.wo[win].cursorline = true
	vim.wo[win].wrap = false
	return buf, win
end

-- Maps the selection keys of a list. pick gets the chosen items.
local function selection_keys(buf, items, pick, close)
	local function opts(desc) return { buffer = buf, nowait = true, desc = desc } end
	vim.keymap.set("n", "<CR>", function() pick({ items[vim.fn.line(".")] }) end, opts("Select this one"))
	vim.keymap.set("x", "<CR>", function()
		local a, b = vim.fn.line("v"), vim.fn.line(".")
		vim.cmd("normal! \27")
		pick(vim.list_slice(items, math.min(a, b), math.max(a, b)))
	end, opts("Select the range"))
	vim.keymap.set("n", "a", function() pick(items) end, opts("Select all"))
	vim.keymap.set("n", "q", close, opts("Close"))
	vim.keymap.set("n", "<Esc>", close, opts("Close"))
end

local function label_of(list, one)
	if #list == 1 then
		return one(list[1])
	end
	return #list .. " items"
end

-- Opens the second step: the items of the other side for a selection.
--
-- With one item on the other side, the review opens at once.
local function second(model, side, chosen)
	local others = side == "commits" and Model.prompts_of(model, chosen) or Model.commits_of(model, chosen)
	local function finish(picked)
		local commits = side == "commits" and chosen or picked
		local prompts = side == "commits" and picked or chosen
		local label = ("%s, %s"):format(
			label_of(commits, function(c) return c.short end),
			label_of(prompts, function(p) return "prompt " .. p.idx end)
		)
		M.review(model, Model.hunks(model, commits, prompts), label)
	end
	if #others == 1 then
		return finish(others)
	end

	local lines = vim.tbl_map(
		function(x) return side == "commits" and prompt_line(model, x, chosen) or commit_line(model, x) end,
		others
	)
	local width = math.min(140, vim.o.columns - 6)
	local height = math.min(#lines, vim.o.lines - 8)
	local title = side == "commits" and " Prompts in the selected commits " or " Commits of the selected prompts "
	local buf, win = list_win(lines, {
		enter = true,
		row = math.floor((vim.o.lines - height) / 2) - 1,
		col = math.floor((vim.o.columns - width) / 2),
		width = width,
		height = height,
		title = title,
		footer = " Enter one   V then Enter range   a all   <BS> back   q close ",
	})
	local function close()
		if vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_close(win, true)
		end
	end
	selection_keys(buf, others, function(picked)
		close()
		finish(picked)
	end, close)
	vim.keymap.set("n", "<BS>", function()
		close()
		M.select(model)
	end, { buffer = buf, nowait = true, desc = "Back" })
end

-- Opens the selector: commits in the top box, prompts in the bottom one.
function M.select(model)
	local width = math.min(140, vim.o.columns - 6)
	local avail = vim.o.lines - 8
	local top_h = math.max(math.min(#model.commits, math.floor(avail / 2)), 1)
	local bot_h = math.max(math.min(#model.prompts, avail - top_h - 2), 1)
	local row = math.floor((vim.o.lines - top_h - bot_h - 4) / 2)
	local col = math.floor((vim.o.columns - width) / 2)

	local commit_lines = vim.tbl_map(function(c) return commit_line(model, c) end, model.commits)
	local prompt_lines = vim.tbl_map(function(p) return prompt_line(model, p, nil) end, model.prompts)

	local top_buf, top_win = list_win(#commit_lines > 0 and commit_lines or { "No commit holds AI edits" }, {
		enter = #model.commits > 0,
		row = row,
		col = col,
		width = width,
		height = top_h,
		title = " Commits with AI edits ",
	})
	local bot_buf, bot_win = list_win(prompt_lines, {
		enter = #model.commits == 0,
		row = row + top_h + 2,
		col = col,
		width = width,
		height = bot_h,
		title = " Prompts with edits in this repository ",
		footer = HELP,
	})

	local function close()
		for _, w in ipairs({ top_win, bot_win }) do
			if vim.api.nvim_win_is_valid(w) then
				vim.api.nvim_win_close(w, true)
			end
		end
	end
	selection_keys(top_buf, model.commits, function(picked)
		close()
		second(model, "commits", picked)
	end, close)
	selection_keys(bot_buf, model.prompts, function(picked)
		close()
		second(model, "prompts", picked)
	end, close)
	vim.keymap.set("n", "<Tab>", function() vim.api.nvim_set_current_win(bot_win) end, { buffer = top_buf })
	vim.keymap.set("n", "<Tab>", function() vim.api.nvim_set_current_win(top_win) end, { buffer = bot_buf })

	-- Leaving both boxes, for example with a mouse click, closes them.
	vim.api.nvim_create_autocmd("WinLeave", {
		buffer = top_buf,
		callback = function()
			vim.schedule(function()
				local cur = vim.api.nvim_get_current_win()
				if cur ~= top_win and cur ~= bot_win then
					close()
				end
			end)
		end,
	})
	vim.api.nvim_create_autocmd("WinLeave", {
		buffer = bot_buf,
		callback = function()
			vim.schedule(function()
				local cur = vim.api.nvim_get_current_win()
				if cur ~= top_win and cur ~= bot_win then
					close()
				end
			end)
		end,
	})
end

-- Opens the selector for the repository that holds the cwd.
function M.open(cfg)
	local model = Model.load(vim.fn.getcwd(), cfg)
	if not model then
		Snacks.notify.warn("Not in a git repository: " .. vim.fn.getcwd())
		return
	end
	if #model.prompts == 0 then
		Snacks.notify.info("No AI edits found in " .. model.root)
		return
	end
	M.select(model)
end

-- Review tab

local function count_in(file, hunks)
	local n = 0
	for _, h in ipairs(hunks) do
		if h.file == file then
			n = n + 1
		end
	end
	return n
end

-- Returns the text of the editor's header.
function M.winbar()
	local s = M.state
	if not s then
		return ""
	end
	local name = rel(s.files[s.idx], s.root):gsub("%%", "%%%%")
	return table.concat({
		"%#Title# " .. name .. " %*",
		("%d/%d"):format(s.idx, #s.files),
		"   ]f [f file   ]e [e hunk   o marks " .. (K.enabled and "on" or "off"),
		"   c to Claude   q close",
	}, "  ")
end

local function hint(buf)
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	if not K.enabled then
		return
	end
	local p = K.hunk_at(buf, vim.fn.line("."))
	if p then
		vim.api.nvim_buf_set_extmark(buf, ns, p.start - 1, 0, {
			virt_text = { { " c: to Claude ", "DiagnosticVirtualTextHint" } },
			virt_text_pos = "eol",
		})
	end
end

local function to_claude()
	local s = M.state
	local buf = vim.api.nvim_get_current_buf()
	local p = K.hunk_at(buf, vim.fn.line("."))
	if not p then
		Snacks.notify.info("The cursor is not on an AI hunk")
		return
	end
	Claude.compose(p.hunk, p.start, s and s.root)
end

-- Marks and removed lines go on and off together in the review.
local function toggle_marks()
	K.enabled = not K.enabled
	K.overlay = K.enabled
	K.refresh_all()
	vim.cmd("redrawstatus")
	hint(vim.api.nvim_get_current_buf())
end

-- Maps the review keys on a buffer, once.
local function map_review_keys(buf)
	local s = M.state
	if s.mapped[buf] then
		return
	end
	s.mapped[buf] = true
	local function map(lhs, fn, desc) vim.keymap.set("n", lhs, fn, { buffer = buf, desc = desc, nowait = true }) end
	map("]f", function() M.show(s.idx % #s.files + 1) end, "Next file")
	map("[f", function() M.show((s.idx - 2) % #s.files + 1) end, "Previous file")
	map("]e", function() K.jump(true) end, "Next AI hunk")
	map("[e", function() K.jump(false) end, "Previous AI hunk")
	map("o", toggle_marks, "Toggle AI marks")
	map("c", to_claude, "Ask Claude about this hunk")
	map("q", M.close, "Close the review")
end

-- Shows file i of the review in the editor window.
function M.show(i)
	local s = M.state
	if not s or not vim.api.nvim_win_is_valid(s.editor) then
		return
	end
	s.idx = i
	vim.api.nvim_set_current_win(s.editor)
	vim.cmd.edit(vim.fn.fnameescape(s.files[i]))
	local buf = vim.api.nvim_get_current_buf()
	map_review_keys(buf)
	K.refresh(buf)
	local starts = vim.b[buf].ai_trail_starts
	if starts and starts[1] then
		vim.api.nvim_win_set_cursor(s.editor, { starts[1], 0 })
		vim.cmd("normal! zz")
	end
	if vim.api.nvim_win_is_valid(s.list) then
		vim.api.nvim_win_set_cursor(s.list, { i, 0 })
	end
	hint(buf)
	vim.cmd("redrawstatus")
end

local function cleanup()
	local s = M.state
	if not s then
		return
	end
	M.state = nil
	pcall(vim.api.nvim_del_augroup_by_name, "ai_trail_review")
	for buf in pairs(s.mapped) do
		if vim.api.nvim_buf_is_valid(buf) then
			for _, lhs in ipairs({ "]f", "[f", "]e", "[e", "o", "c", "q" }) do
				pcall(vim.keymap.del, "n", lhs, { buffer = buf })
			end
			vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		end
	end
	K.enabled = false
	K.refresh_all()
end

-- Closes the review tab and removes its keys and marks.
function M.close()
	local s = M.state
	cleanup()
	if s and vim.api.nvim_tabpage_is_valid(s.tab) then
		if #vim.api.nvim_list_tabpages() > 1 then
			vim.cmd.tabclose(vim.api.nvim_tabpage_get_number(s.tab))
		end
	end
end

-- Opens the review tab for hunks.
function M.review(model, hunks, label)
	if #hunks == 0 then
		Snacks.notify.info("No AI hunks in " .. label)
		return
	end
	if M.state then
		M.close()
	end

	local files, seen = {}, {}
	for _, h in ipairs(hunks) do
		if not seen[h.file] then
			seen[h.file] = true
			files[#files + 1] = h.file
		end
	end
	table.sort(files, function(a, b) return rel(a, model.root) < rel(b, model.root) end)

	vim.cmd("tabnew")
	local editor = vim.api.nvim_get_current_win()
	vim.cmd("topleft 40vnew")
	local list = vim.api.nvim_get_current_win()
	local list_buf = vim.api.nvim_get_current_buf()
	local lines = vim.tbl_map(function(f) return ("%s (%d)"):format(rel(f, model.root), count_in(f, hunks)) end, files)
	vim.api.nvim_buf_set_lines(list_buf, 0, -1, false, lines)
	vim.bo[list_buf].buftype = "nofile"
	vim.bo[list_buf].bufhidden = "wipe"
	vim.bo[list_buf].modifiable = false
	vim.wo[list].winfixwidth = true
	vim.wo[list].cursorline = true
	vim.wo[list].number = false
	vim.wo[list].winbar = "%#Title# " .. label:gsub("%%", "%%%%") .. " %*"

	M.state = {
		tab = vim.api.nvim_get_current_tabpage(),
		editor = editor,
		list = list,
		files = files,
		hunks = hunks,
		root = model.root,
		idx = 1,
		mapped = {},
	}
	vim.wo[editor].winbar = "%{%v:lua.require'ai_trail.review'.winbar()%}"

	local function lmap(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = list_buf, nowait = true }) end
	lmap("<CR>", function() M.show(vim.fn.line(".")) end)
	lmap("]f", function() M.show(M.state.idx % #files + 1) end)
	lmap("[f", function() M.show((M.state.idx - 2) % #files + 1) end)
	lmap("q", M.close)

	local group = vim.api.nvim_create_augroup("ai_trail_review", { clear = true })
	vim.api.nvim_create_autocmd("CursorMoved", {
		group = group,
		callback = function(ev)
			if M.state and vim.api.nvim_get_current_win() == M.state.editor then
				hint(ev.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd("TabClosed", {
		group = group,
		callback = function()
			if M.state and not vim.api.nvim_tabpage_is_valid(M.state.tab) then
				cleanup()
			end
		end,
	})

	K.overlay = true
	K.set_scope(label, hunks)
	M.show(1)
end

return M
