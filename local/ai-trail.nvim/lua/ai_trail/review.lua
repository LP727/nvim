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
local Tree = require("ai_trail.tree")
local Keys = require("ai_trail.keys")

local M = {}

local ns = vim.api.nvim_create_namespace("ai_trail_review")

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
	local when = c.time and os.date("%m-%d %H:%M", c.time) or "           "
	if model.git_only then
		return ("%-8s %s  %-9s %s"):format(c.short, when, plural(#c.hunks, "hunk"), c.subject)
	end
	local prompts = Model.prompts_of(model, { c })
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

local sel_ns = vim.api.nvim_create_namespace("ai_trail_select")

local COLORS = { commits = "AiTrailCommits", prompts = "AiTrailPrompts", files = "AiTrailFiles", keys = "AiTrailKeys" }

local BANNER = {
	" █████╗ ██╗      ████████╗██████╗  █████╗ ██╗██╗",
	"██╔══██╗██║      ╚══██╔══╝██╔══██╗██╔══██╗██║██║",
	"███████║██║█████╗   ██║   ██████╔╝███████║██║██║",
	"██╔══██║██║╚════╝   ██║   ██╔══██╗██╔══██║██║██║",
	"██║  ██║██║         ██║   ██║  ██║██║  ██║██║███████╗",
	"╚═╝  ╚═╝╚═╝         ╚═╝   ╚═╝  ╚═╝╚═╝  ╚═╝╚═╝╚══════╝",
}

local function define_colors()
	vim.api.nvim_set_hl(0, "AiTrailCommits", { fg = "#7E9CD8", bold = true, default = true })
	vim.api.nvim_set_hl(0, "AiTrailPrompts", { fg = "#FFA066", bold = true, default = true })
	vim.api.nvim_set_hl(0, "AiTrailKeys", { fg = "#E6C384", bold = true, default = true })
	vim.api.nvim_set_hl(0, "AiTrailBanner", { link = "Title", default = true })
	vim.api.nvim_set_hl(0, "AiTrailFiles", { fg = "#957FB8", bold = true, default = true })
end

-- Opens a scratch float. cfg.color names the border and title highlight.
local function float(lines, cfg)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].bufhidden = "wipe"
	local win = vim.api.nvim_open_win(buf, cfg.enter or false, {
		relative = "editor",
		row = cfg.row,
		col = cfg.col,
		width = cfg.width,
		height = cfg.height,
		border = cfg.border or "rounded",
		style = "minimal",
		title = cfg.title,
		focusable = cfg.focusable ~= false,
	})
	if cfg.color then
		vim.wo[win].winhighlight = ("FloatBorder:%s,FloatTitle:%s"):format(cfg.color, cfg.color)
	end
	vim.wo[win].wrap = false
	return buf, win
end

local function set_lines(buf, lines)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
end

-- Lists the files of hunks with their hunk count, sorted by path.
local function file_lines(hunks, root)
	local count, files = {}, {}
	for _, h in ipairs(hunks) do
		if not count[h.file] then
			count[h.file] = 0
			files[#files + 1] = h.file
		end
		count[h.file] = count[h.file] + 1
	end
	table.sort(files, function(a, b) return rel(a, root) < rel(b, root) end)
	return vim.tbl_map(function(f) return ("%s (%d)"):format(rel(f, root), count[f]) end, files)
end

-- Opens list boxes under a help box, with a files box on their right.
--
-- Each box is { kind, title, items, lines, hunks = fn(items), pick = fn(items) }.
-- Enter picks the item under the cursor, or the range started with r.
-- a picks every item. Left and right move between boxes.
-- opts.help holds { key, description } pairs and opts.back reopens the
-- previous step.
local function chooser(boxes, opts)
	define_colors()
	local width = math.min(160, vim.o.columns - 4)
	local left_w = math.floor(width * 0.6)
	local right_w = width - left_w - 2
	local INTRO = "Keybinds to navigate this menu:"
	local help_h = #Keys.render(opts.help, width - 2, INTRO)

	-- The banner and the line under it are left out when the lists would
	-- get fewer than three lines each.
	local banner_h = opts.banner and #BANNER + 1 or 0
	if vim.o.lines - 6 - banner_h - (help_h + 2) - 2 * #boxes < 3 * #boxes then
		banner_h = 0
	end
	local avail = vim.o.lines - 6 - banner_h - (help_h + 2) - 2 * #boxes
	local heights, used = {}, 0
	for i, b in ipairs(boxes) do
		local share = i == #boxes and (avail - used) or math.floor(avail / #boxes)
		heights[i] = math.max(math.min(#b.lines, share), 1)
		used = used + heights[i]
	end
	local list_span = used + 2 * (#boxes - 1)
	local row = math.max(math.floor((vim.o.lines - banner_h - (help_h + 2) - (list_span + 2)) / 2) - 1, 0)
	local col = math.floor((vim.o.columns - width) / 2)

	local wins = {}
	if banner_h > 0 then
		local banner_w = vim.fn.strdisplaywidth(BANNER[5])
		local _, banner_win = float(BANNER, {
			row = row,
			col = col + math.floor((width - banner_w) / 2),
			width = banner_w,
			height = #BANNER,
			focusable = false,
			border = "none",
		})
		vim.wo[banner_win].winhighlight = "Normal:AiTrailBanner,NormalFloat:AiTrailBanner"
		wins[#wins + 1] = banner_win
		row = row + banner_h
	end
	Keys.define_colors()
	local help_buf, help_win = float({}, {
		row = row,
		col = col,
		width = width,
		height = help_h,
		title = " Keybindings ",
		color = COLORS.keys,
		focusable = false,
	})
	Keys.fill(help_buf, opts.help, width - 2, INTRO)
	wins[#wins + 1] = help_win

	local list_row = row + help_h + 2
	local files_buf, files_win = float({}, {
		row = list_row,
		col = col + left_w + 2,
		width = right_w,
		height = list_span,
		title = " Files ",
		color = COLORS.files,
		focusable = false,
	})
	wins[#wins + 1] = files_win

	local box_wins = {}
	for i, b in ipairs(boxes) do
		local buf, win = float(b.lines, {
			enter = i == 1,
			row = list_row,
			col = col,
			width = left_w,
			height = heights[i],
			title = " " .. b.title .. " ",
			color = COLORS[b.kind],
		})
		vim.wo[win].cursorline = true
		b.buf, b.win = buf, win
		box_wins[i] = win
		wins[#wins + 1] = win
		list_row = list_row + heights[i] + 2
	end

	local closing = false
	local function close()
		closing = true
		for _, w in ipairs(wins) do
			if vim.api.nvim_win_is_valid(w) then
				vim.api.nvim_win_close(w, true)
			end
		end
	end

	for i, b in ipairs(boxes) do
		local start -- line where r started a range, or nil
		local function chosen()
			local cur = vim.fn.line(".")
			if not start then
				return { b.items[cur] }
			end
			return vim.list_slice(b.items, math.min(start, cur), math.max(start, cur))
		end
		local function update()
			if closing or not vim.api.nvim_buf_is_valid(files_buf) then
				return
			end
			vim.api.nvim_buf_clear_namespace(b.buf, sel_ns, 0, -1)
			if #b.items == 0 then
				set_lines(files_buf, {})
				return
			end
			local cur = vim.fn.line(".")
			if start then
				for l = math.min(start, cur), math.max(start, cur) do
					vim.api.nvim_buf_set_extmark(b.buf, sel_ns, l - 1, 0, { line_hl_group = "Visual" })
				end
			end
			local lines = file_lines(b.hunks(chosen()), opts.root)
			set_lines(files_buf, lines)
			vim.api.nvim_win_set_config(files_win, { title = (" Files (%d) "):format(#lines) })
		end
		local function pick(items)
			if #b.items == 0 then
				return
			end
			close()
			b.pick(items)
		end
		local function map(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = b.buf, nowait = true }) end
		map("<CR>", function() pick(chosen()) end)
		vim.keymap.set("x", "<CR>", function()
			local a, z = vim.fn.line("v"), vim.fn.line(".")
			vim.cmd("normal! \27")
			pick(vim.list_slice(b.items, math.min(a, z), math.max(a, z)))
		end, { buffer = b.buf, nowait = true })
		map("r", function()
			start = not start and vim.fn.line(".") or nil
			update()
		end)
		map("a", function() pick(b.items) end)
		map("q", close)
		map("<Esc>", close)
		if #boxes > 1 then
			local other = box_wins[i % #boxes + 1]
			map("<Left>", function() vim.api.nvim_set_current_win(other) end)
			map("<Right>", function() vim.api.nvim_set_current_win(other) end)
		end
		if opts.back then
			map("<BS>", function()
				close()
				opts.back()
			end)
		end
		vim.api.nvim_create_autocmd({ "CursorMoved", "BufEnter" }, { buffer = b.buf, callback = update })

		-- Leaving the boxes, for example with a mouse click, closes them.
		vim.api.nvim_create_autocmd("WinLeave", {
			buffer = b.buf,
			callback = function()
				vim.schedule(function()
					if not closing and not vim.list_contains(box_wins, vim.api.nvim_get_current_win()) then
						close()
					end
				end)
			end,
		})
	end
	vim.api.nvim_exec_autocmds("CursorMoved", { buffer = boxes[1].buf })
end

local function label_of(list, one)
	if #list == 1 then
		return one(list[1])
	end
	return #list .. " items"
end

-- Opens the second step: the items of the other side for a selection.
--
-- Only a single commit or a single prompt gets the second step. A range,
-- or one item on the other side, opens the review at once with every item
-- of the other side.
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
	-- Plain git history has no prompts: the commits go straight to review.
	if #others == 0 and side == "commits" then
		return M.review(model, Model.hunks(model, chosen, nil), label_of(chosen, function(c) return c.short end))
	end
	if #chosen > 1 or #others == 1 then
		return finish(others)
	end

	local kind = side == "commits" and "prompts" or "commits"
	chooser({
		{
			kind = kind,
			title = kind == "prompts" and "Prompts" or "Commits",
			items = others,
			lines = vim.tbl_map(
				function(x) return kind == "prompts" and prompt_line(model, x, chosen) or commit_line(model, x) end,
				others
			),
			hunks = function(items)
				if kind == "prompts" then
					return Model.hunks(model, chosen, items)
				end
				return Model.hunks(model, items, chosen)
			end,
			pick = finish,
		},
	}, {
		help = {
			{ "Enter", "select" },
			{ "r", "range selection" },
			{ "a", "all" },
			{ "Backspace", "back" },
			{ "q", "quit" },
		},
		root = model.root,
		back = function() M.select(model) end,
	})
end

-- Opens the selector: commits in the top box, prompts in the bottom one.
function M.select(model)
	chooser({
		{
			kind = "commits",
			title = "Commits",
			items = model.commits,
			lines = vim.tbl_map(function(c) return commit_line(model, c) end, model.commits),
			hunks = function(items) return Model.hunks(model, items, nil) end,
			pick = function(items) second(model, "commits", items) end,
		},
		{
			kind = "prompts",
			title = "Prompts",
			items = model.prompts,
			lines = vim.tbl_map(function(p) return prompt_line(model, p, nil) end, model.prompts),
			hunks = function(items) return Model.hunks(model, nil, items) end,
			pick = function(items) second(model, "prompts", items) end,
		},
	}, {
		help = {
			{ "Enter", "select" },
			{ "r", "range selection" },
			{ "a", "all" },
			{ "← →", "next box" },
			{ "q", "quit" },
		},
		root = model.root,
		banner = true,
	})
end

-- Opens the selector for the repository that holds the cwd.
function M.open(cfg)
	local model = Model.load(vim.fn.getcwd(), cfg)
	if not model then
		Snacks.notify.warn("Not in a git repository: " .. vim.fn.getcwd())
		return
	end
	if #model.commits == 0 then
		Snacks.notify.info("No commits or changes in " .. model.root)
		return
	end
	M.select(model)
end

-- Review tab

local tree_ns = vim.api.nvim_create_namespace("ai_trail_tree")

local KEYS = {
	{ "]f [f", "prev,next file" },
	{ "]e [e", "prev,next hunk" },
	{ "c", "send to Claude" },
	{ "o", "hunk overlay toggle" },
	{ "q", "close" },
}

-- Places the Keybindings box over the strip above the editor.
--
-- The strip is an empty window that keeps the box off the file. The box
-- is a float on top of it, as only floats have a border.
local function place_keys()
	local s = M.state
	if not s or not vim.api.nvim_win_is_valid(s.strip) or not vim.api.nvim_win_is_valid(s.keys_win) then
		return
	end
	local width = math.max(vim.api.nvim_win_get_width(s.strip) - 2, 10)
	local height = Keys.fill(s.keys_buf, KEYS, width)
	vim.api.nvim_win_set_height(s.strip, height + 2)
	vim.api.nvim_win_set_config(s.keys_win, {
		relative = "win",
		win = s.strip,
		row = 0,
		col = 0,
		width = width,
		height = height,
	})
end

-- Returns the text of the editor's header: the file and its rank.
function M.winbar()
	local s = M.state
	if not s then
		return ""
	end
	local file = s.files[s.idx]
	local name = rel(file, s.root):gsub("%%", "%%%%")
	local note = s.shown_at[file] and ("  %#Comment#removed, shown as of " .. s.shown_at[file] .. "%*") or ""
	return ("%%#Title# %s %%*  %d/%d%s"):format(name, s.idx, #s.files, note)
end

local function hint(buf)
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	if not K.enabled then
		return
	end
	local row = vim.fn.line(".")
	local p = K.hunk_at(buf, row)
	if p then
		local block = K.block_at(buf, row)
		vim.api.nvim_buf_set_extmark(buf, ns, (block and block.start or p.start) - 1, 0, {
			virt_text = { { " c: send to Claude ", "DiagnosticVirtualTextHint" } },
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
	hint(vim.api.nvim_get_current_buf())
end

-- Draws the file tree and remembers which line holds which item.
local function draw_tree()
	local s = M.state
	local lines, items, hls = Tree.render(s.tree, s.collapsed)
	s.items = items
	vim.bo[s.tree_buf].modifiable = true
	vim.api.nvim_buf_set_lines(s.tree_buf, 0, -1, false, lines)
	vim.bo[s.tree_buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(s.tree_buf, tree_ns, 0, -1)
	for _, h in ipairs(hls) do
		vim.api.nvim_buf_set_extmark(s.tree_buf, tree_ns, h[1] - 1, h[2], { end_col = h[3], hl_group = h[4] })
	end
end

-- Moves the tree cursor to the line of a file, unfolding its folders.
local function reveal(file)
	local s = M.state
	local path = rel(file, s.root)
	for dir in pairs(s.collapsed) do
		if path:sub(1, #dir + 1) == dir .. "/" then
			s.collapsed[dir] = nil
		end
	end
	draw_tree()
	for i, it in ipairs(s.items) do
		if it.file == file and vim.api.nvim_win_is_valid(s.tree_win) then
			vim.api.nvim_win_set_cursor(s.tree_win, { i, 0 })
		end
	end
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
	map("]e", function() M.next_hunk(true) end, "Next AI hunk")
	map("[e", function() M.next_hunk(false) end, "Previous AI hunk")
	map("o", toggle_marks, "Toggle the hunk overlay")
	map("c", to_claude, "Send this hunk to Claude")
	map("q", M.close, "Close the review")
end

-- Moves to the next or previous hunk, across files.
--
-- Past the last hunk of a file, the next file with hunks opens at its
-- first one. Before the first hunk, the previous file opens at its last.
function M.next_hunk(forward)
	local s = M.state
	if K.jump(forward, false) then
		return
	end
	local step = forward and 1 or -1
	for n = 1, #s.files do
		local i = (s.idx - 1 + step * n) % #s.files + 1
		M.show(i)
		local starts = vim.b.ai_trail_starts
		if starts and #starts > 0 then
			if not forward then
				vim.api.nvim_win_set_cursor(0, { starts[#starts], 0 })
				vim.cmd("normal! zz")
				hint(vim.api.nvim_get_current_buf())
			end
			return
		end
	end
end

-- Opens a file that this checkout no longer has, as of its newest commit.
--
-- The buffer is read-only, and stands for the file so its hunks are marked.
-- A hunk that removed the file itself shows the file before that commit.
local function open_removed(file)
	local s = M.state
	local newest, path
	for _, h in ipairs(s.hunks) do
		local c = s.owner[h]
		if h.file == file then
			path = path or h.path
			if c and c.sha and (not newest or c.time > newest.time) then
				newest = c
			end
		end
	end
	local rev = newest and newest.sha or "HEAD"
	local function show_at(r)
		local out = vim.system({ "git", "-C", s.root, "show", r .. ":" .. (path or "") }, { text = true }):wait()
		return out.code == 0 and out.stdout or nil
	end
	local text = (show_at(rev) or show_at(rev .. "^") or ""):gsub("\n$", "")
	local name = ("ai-trail://%s/%s"):format(newest and newest.short or "HEAD", path or file)
	local buf = vim.fn.bufnr(name)
	if buf == -1 then
		buf = vim.api.nvim_create_buf(true, true)
		vim.api.nvim_buf_set_name(buf, name)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true, trimempty = false }))
		vim.bo[buf].modifiable = false
		vim.bo[buf].bufhidden = "hide"
		vim.bo[buf].filetype = vim.filetype.match({ filename = file }) or ""
		vim.b[buf].ai_trail_file = file
		s.removed_bufs[#s.removed_bufs + 1] = buf
	end
	vim.api.nvim_win_set_buf(s.editor, buf)
	s.shown_at[file] = newest and newest.short or "HEAD"
end

-- Shows file i of the review in the editor window.
function M.show(i)
	local s = M.state
	if not s or not vim.api.nvim_win_is_valid(s.editor) then
		return
	end
	s.idx = i
	vim.api.nvim_set_current_win(s.editor)
	if vim.fn.filereadable(s.files[i]) == 1 then
		vim.cmd.edit(vim.fn.fnameescape(s.files[i]))
	else
		open_removed(s.files[i])
	end
	local buf = vim.api.nvim_get_current_buf()
	map_review_keys(buf)
	K.refresh(buf)
	local starts = vim.b[buf].ai_trail_starts
	if starts and starts[1] then
		vim.api.nvim_win_set_cursor(s.editor, { starts[1], 0 })
		vim.cmd("normal! zz")
	end
	reveal(s.files[i])
	hint(buf)
	vim.cmd("redrawstatus")
end

-- Opens the file on a tree line, or folds and unfolds the folder there.
local function activate(line)
	local s = M.state
	local it = s and s.items[line]
	if not it then
		return
	end
	if it.dir then
		s.collapsed[it.dir] = not s.collapsed[it.dir] or nil
		draw_tree()
		vim.api.nvim_win_set_cursor(s.tree_win, { math.min(line, #s.items), 0 })
		return
	end
	for i, f in ipairs(s.files) do
		if f == it.file then
			return M.show(i)
		end
	end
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
	for _, buf in ipairs(s.removed_bufs) do
		if vim.api.nvim_buf_is_valid(buf) then
			pcall(vim.api.nvim_buf_delete, buf, { force = true })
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

local function scratch(lines)
	local buf = vim.api.nvim_get_current_buf()
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = false
	local win = vim.api.nvim_get_current_win()
	vim.wo[win].winfixwidth = true
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].signcolumn = "no"
	vim.wo[win].statuscolumn = ""
	vim.wo[win].wrap = false
	return buf, win
end

-- Opens the review tab for hunks.
--
-- The left column holds the keys over the file tree. The editor on the
-- right shows one file at a time, with its AI hunks marked.
function M.review(model, hunks, label)
	if #hunks == 0 then
		Snacks.notify.info("No AI hunks in " .. label)
		return
	end
	if M.state then
		M.close()
	end

	local stats, entries = {}, {}
	for _, h in ipairs(hunks) do
		local add, del = T.stat(h)
		local st = stats[h.file]
		if not st then
			st = {
				rel = rel(h.file, model.root),
				file = h.file,
				add = 0,
				del = 0,
				gone = vim.fn.filereadable(h.file) == 0,
			}
			stats[h.file] = st
			entries[#entries + 1] = st
		end
		st.add, st.del = st.add + add, st.del + del
		if h.spot then
			st.spots = (st.spots or 0) + 1
			st.label = plural(st.spots, "spot")
		end
	end
	local tree = Tree.build(entries)

	vim.cmd("tabnew")
	local editor = vim.api.nvim_get_current_win()
	vim.cmd("topleft 44vnew")
	local tree_buf, tree_win = scratch({})
	vim.wo[tree_win].cursorline = true
	vim.wo[tree_win].winbar = "%#Title# " .. label:gsub("%%", "%%%%") .. " %*"

	vim.api.nvim_set_current_win(editor)
	vim.cmd("aboveleft 3new")
	local _, strip = scratch({})
	vim.wo[strip].winfixheight = true
	vim.wo[strip].winfixwidth = false
	vim.wo[strip].winbar = ""
	define_colors()
	Keys.define_colors()
	local keys_buf = vim.api.nvim_create_buf(false, true)
	vim.bo[keys_buf].bufhidden = "wipe"
	local keys_win = vim.api.nvim_open_win(keys_buf, false, {
		relative = "win",
		win = strip,
		row = 0,
		col = 0,
		width = 10,
		height = 1,
		border = "rounded",
		style = "minimal",
		title = " Keybindings ",
		focusable = false,
	})
	vim.wo[keys_win].winhighlight = "FloatBorder:AiTrailKeys,FloatTitle:AiTrailKeys"
	vim.api.nvim_set_current_win(tree_win)

	M.state = {
		tab = vim.api.nvim_get_current_tabpage(),
		editor = editor,
		tree_win = tree_win,
		tree_buf = tree_buf,
		tree = tree,
		collapsed = {},
		items = {},
		files = model.order or Tree.order(tree),
		hunks = hunks,
		owner = model.owner,
		shown_at = {},
		removed_bufs = {},
		root = model.root,
		idx = 1,
		mapped = {},
		strip = strip,
		keys_win = keys_win,
		keys_buf = keys_buf,
	}
	place_keys()
	vim.wo[editor].winbar = "%{%v:lua.require'ai_trail.review'.winbar()%}"
	draw_tree()

	local function tmap(lhs, fn, buf) vim.keymap.set("n", lhs, fn, { buffer = buf or tree_buf, nowait = true }) end
	tmap("<CR>", function() activate(vim.fn.line(".")) end)
	tmap("<LeftRelease>", function() activate(vim.fn.line(".")) end)
	tmap("]f", function() M.show(M.state.idx % #M.state.files + 1) end)
	tmap("[f", function() M.show((M.state.idx - 2) % #M.state.files + 1) end)
	tmap("q", M.close)

	local group = vim.api.nvim_create_augroup("ai_trail_review", { clear = true })
	vim.api.nvim_create_autocmd("CursorMoved", {
		group = group,
		callback = function(ev)
			if M.state and vim.api.nvim_get_current_win() == M.state.editor then
				hint(ev.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, { group = group, callback = place_keys })

	-- The strip only holds space for the box: the cursor goes back to the file.
	vim.api.nvim_create_autocmd("WinEnter", {
		group = group,
		callback = function()
			if M.state and vim.api.nvim_get_current_win() == M.state.strip then
				vim.api.nvim_set_current_win(M.state.editor)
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
