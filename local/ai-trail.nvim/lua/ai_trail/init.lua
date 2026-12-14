-- Pickers that lead from a Claude Code prompt to the code it changed.
--
-- Sessions and commits lead to prompts, prompts lead to edits, and edits
-- open the file. Picking a prompt, a commit or a list of edits makes its
-- hunks the scope that the buffer marks show.
local T = require("ai_trail.transcript")
local G = require("ai_trail.git")
local K = require("ai_trail.marks")

local M = {}

M.config = {
	-- How many of the most recent transcripts are opened to find sessions.
	scan = 300,
	-- How many sessions of a repository are searched for a commit's edits.
	sessions = 20,
	-- How many commits of HEAD are searched for AI edits.
	depth = 100,
	-- How the file of an edit opens: a snacks action name.
	open = "tabdrop",
}

local function rel(file)
	local cwd = vim.fn.getcwd() .. "/"
	if file:sub(1, #cwd) == cwd then
		return file:sub(#cwd + 1)
	end
	return vim.fn.fnamemodify(file, ":~")
end

-- Returns a file's lines, from its buffer when loaded so unsaved edits count.
local function file_lines(path, cache)
	if cache[path] == nil then
		local buf = vim.fn.bufnr(path)
		if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
			cache[path] = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		elseif vim.fn.filereadable(path) == 1 then
			cache[path] = vim.fn.readfile(path)
		else
			cache[path] = false
		end
	end
	return cache[path] or nil
end

local function newer(a, b)
	local ta, tb = T.epoch(a.time) or 0, T.epoch(b.time) or 0
	if ta ~= tb then
		return ta > tb
	end
	return a.idx > b.idx
end

-- Groups hunks by prompt, newest prompt first, hunks in the order made.
local function by_prompt(hunks)
	local groups, prompts = {}, {}
	for _, h in ipairs(hunks) do
		if not groups[h.prompt] then
			groups[h.prompt] = {}
			prompts[#prompts + 1] = h.prompt
		end
		table.insert(groups[h.prompt], h)
	end
	table.sort(prompts, newer)
	local entries = {}
	for _, p in ipairs(prompts) do
		entries[#entries + 1] = { prompt = p, hunks = groups[p] }
	end
	return entries
end

-- Lists the short shas of the commits that hold some of the hunks.
local function shas(hunks, map)
	local out, seen = {}, {}
	for _, h in ipairs(hunks) do
		local c = map and map[h]
		if c and not seen[c] then
			seen[c] = true
			out[#out + 1] = c.short
		end
	end
	return out
end

local function sha_cell(hunks, map)
	local list = shas(hunks, map)
	local text = list[1] and (list[1] .. (#list > 1 and "+" or "")) or ""
	return { ("%-9s "):format(text), "Identifier" }
end

local function prompt_markdown(p, hunks, map)
	local out = {
		("# Prompt %d, %s"):format(p.idx, T.local_time(p.time)),
		"",
		"Session: " .. (p.session and p.session.title or "?"),
		"",
		p.text,
		"",
	}
	if #p.answer > 0 then
		vim.list_extend(out, { "# Answer", "", table.concat(p.answer, "\n\n"), "" })
	end
	if #hunks > 0 then
		vim.list_extend(out, { "# Edits", "" })
		for _, h in ipairs(hunks) do
			local add, del = T.stat(h)
			local c = map and map[h]
			out[#out + 1] = ("- %s:%d +%d -%d%s"):format(
				rel(h.file),
				T.first_change(h),
				add,
				del,
				c and (" in " .. c.short) or ""
			)
		end
	end
	return table.concat(out, "\n")
end

-- Opens a tab with a file before and after the AI edits among hunks.
--
-- Before is the file ahead of the first of those edits. After is the file
-- right after the last one. Changes made in between by anything else show
-- too. When the transcript holds no copy of the file, both sides hold only
-- the lines of the hunks.
function M.compare(path, hunks, label)
	local edits, seen = {}, {}
	for i, h in ipairs(hunks) do
		if h.file == path and not seen[h.edit] then
			seen[h.edit] = i
			edits[#edits + 1] = h.edit
		end
	end
	if #edits == 0 then
		Snacks.notify.info("No AI edits of " .. rel(path) .. " in " .. (label or "this scope"))
		return
	end
	table.sort(edits, function(a, b)
		local ta, tb = T.epoch(a.time) or 0, T.epoch(b.time) or 0
		if ta ~= tb then
			return ta < tb
		end
		return seen[a] < seen[b]
	end)

	local before, after = T.before(edits[1]), T.after(edits[#edits])
	if not before or not after then
		before, after = {}, {}
		for _, e in ipairs(edits) do
			for _, h in ipairs(e.hunks) do
				before[#before + 1] = ("@@ line %d"):format(h.old_start)
				after[#after + 1] = ("@@ line %d"):format(h.new_start)
				for _, l in ipairs(h.lines) do
					local c = l:sub(1, 1)
					if c ~= "+" then
						before[#before + 1] = l:sub(2)
					end
					if c ~= "-" then
						after[#after + 1] = l:sub(2)
					end
				end
			end
		end
		Snacks.notify.warn("The transcript has no copy of " .. rel(path) .. ": showing the hunks only")
	end

	local ft = vim.filetype.match({ filename = path }) or ""
	local function side(lines, name)
		local buf = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].buftype = "nofile"
		vim.bo[buf].bufhidden = "wipe"
		vim.bo[buf].swapfile = false
		vim.bo[buf].modifiable = false
		vim.bo[buf].filetype = ft
		pcall(vim.api.nvim_buf_set_name, buf, ("ai-trail://%s/%d/%s"):format(name, buf, rel(path)))
		vim.cmd("diffthis")
	end
	vim.cmd("tabnew")
	side(before, "before")
	vim.cmd("rightbelow vnew")
	side(after, "after")
end

-- Picks a hunk. Confirming one opens its file at the hunk.
--
-- opts: hunks, title, label (the scope's name), map (hunk to commit),
-- back (reopens the previous picker).
function M.pick_edits(opts)
	local items, cache = {}, {}
	for _, e in ipairs(by_prompt(opts.hunks)) do
		for _, h in ipairs(e.hunks) do
			local lines = file_lines(h.file, cache)
			local line, found = T.locate(lines, h)
			local add, del = T.stat(h)
			items[#items + 1] = {
				text = ("%d %s %s %s"):format(e.prompt.idx, rel(h.file), T.anchor(h) or "", T.summary(e.prompt.text)),
				file = h.file,
				pos = { line, 0 },
				diff = T.hunk_diff(h, rel(h.file)),
				hunk = h,
				add = add,
				del = del,
				found = found,
				gone = lines == nil,
			}
		end
	end
	if #items == 0 then
		Snacks.notify.info("No edits recorded for " .. opts.label)
		return
	end
	local several = #by_prompt(opts.hunks) > 1

	Snacks.picker({
		title = opts.title,
		items = items,
		preview = "diff",
		sort = { fields = { "score:desc", "idx" } },
		format = function(item)
			local ret = { { ("%3d "):format(item.hunk.prompt.idx), "Number" } }
			if opts.map then
				ret[#ret + 1] = sha_cell({ item.hunk }, opts.map)
			end
			vim.list_extend(ret, {
				{ ("%s:%d "):format(rel(item.file), item.pos[1]), "Directory" },
				{ ("+%d "):format(item.add), "Added" },
				{ ("-%d "):format(item.del), "Removed" },
			})
			if item.gone then
				ret[#ret + 1] = { "file gone ", "WarningMsg" }
			elseif not item.found then
				-- The added text is not in the file: the line is a guess.
				ret[#ret + 1] = { "moved or reverted ", "WarningMsg" }
			end
			if several then
				ret[#ret + 1] = { T.summary(item.hunk.prompt.text), "Comment" }
			end
			return ret
		end,
		confirm = { "ai_scope", M.config.open },
		actions = {
			ai_scope = function() K.set_scope(opts.label, opts.hunks) end,
			ai_compare = function(picker, item)
				if item then
					picker:close()
					K.set_scope(opts.label, opts.hunks)
					M.compare(item.file, opts.hunks, opts.label)
				end
			end,
			ai_back = function(picker)
				if opts.back then
					picker:close()
					opts.back()
				end
			end,
		},
		win = {
			input = {
				keys = {
					["<a-c>"] = { "ai_compare", mode = { "n", "i" }, desc = "File before and after" },
					["<a-b>"] = { "ai_back", mode = { "n", "i" }, desc = "Back" },
				},
			},
		},
	})
end

-- Picks a prompt. Confirming one lists its edits.
--
-- opts: entries ({ prompt, hunks } newest first), title, label, map,
-- multi (prompts from several sessions), back.
function M.pick_prompts(opts)
	local items = {}
	for _, e in ipairs(opts.entries) do
		local p = e.prompt
		items[#items + 1] = {
			text = p.text .. (opts.multi and (" " .. p.session.title) or ""),
			entry = e,
			preview = { text = prompt_markdown(p, e.hunks, opts.map), ft = "markdown" },
		}
	end
	local function reopen() M.pick_prompts(opts) end
	local function edits(hunks, title, label)
		K.set_scope(label, hunks)
		M.pick_edits({ hunks = hunks, title = title, label = label, map = opts.map, back = reopen })
	end

	Snacks.picker({
		title = opts.title,
		items = items,
		preview = "preview",
		sort = { fields = { "score:desc", "idx" } },
		format = function(item)
			local p, n = item.entry.prompt, #item.entry.hunks
			local ret = {
				{ ("%3d "):format(p.idx), "Number" },
				{ T.local_time(p.time) .. " ", "Comment" },
				{
					n > 0 and ("%3d %-5s "):format(n, n == 1 and "edit" or "edits") or "          ",
					n > 0 and "Added" or "Comment",
				},
			}
			if opts.map then
				ret[#ret + 1] = sha_cell(item.entry.hunks, opts.map)
			end
			ret[#ret + 1] = { T.summary(p.text) .. " ", "Normal" }
			if opts.multi then
				ret[#ret + 1] = { p.session.title, "Comment" }
			end
			return ret
		end,
		confirm = function(picker, item)
			if not item then
				return
			end
			local e = item.entry
			if #e.hunks == 0 then
				Snacks.notify.info("This prompt made no edits")
				return
			end
			picker:close()
			local label = ("%s, prompt %d"):format(opts.label, e.prompt.idx)
			edits(e.hunks, ("AI edits of prompt %d: %s"):format(e.prompt.idx, T.summary(e.prompt.text)), label)
		end,
		actions = {
			ai_all = function(picker)
				picker:close()
				local all = {}
				for _, e in ipairs(opts.entries) do
					vim.list_extend(all, e.hunks)
				end
				edits(all, "AI edits: " .. opts.label, opts.label)
			end,
			ai_back = function(picker)
				if opts.back then
					picker:close()
					opts.back()
				end
			end,
			ai_sessions = function(picker)
				picker:close()
				M.sessions()
			end,
		},
		win = {
			input = {
				keys = {
					["<a-a>"] = { "ai_all", mode = { "n", "i" }, desc = "All edits listed here" },
					["<a-b>"] = { "ai_back", mode = { "n", "i" }, desc = "Back" },
					["<a-s>"] = { "ai_sessions", mode = { "n", "i" }, desc = "Pick another session" },
				},
			},
		},
	})
end

-- Returns the newest session that ran in the cwd, or nil.
local function latest_session(quiet)
	local s = T.sessions({ cwd = vim.fn.getcwd(), scan = M.config.scan, limit = 1 })[1]
	if not s and not quiet then
		Snacks.notify.warn("No Claude Code session ran in " .. vim.fn.getcwd())
	end
	return s
end

local function session_hunks(s)
	local all = {}
	for _, p in ipairs(T.load(s)) do
		vim.list_extend(all, p.hunks)
	end
	return all
end

-- Lists the prompts of a session, newest first, with their commits.
--
-- opts.session defaults to the newest session that ran in the cwd.
function M.prompts(opts)
	opts = opts or {}
	local s = opts.session or latest_session()
	if not s then
		return M.sessions({ all = true })
	end
	G.depth = M.config.depth
	local prompts = T.load(s)
	local map = G.map(vim.fn.getcwd(), session_hunks(s))
	local entries = {}
	for i = #prompts, 1, -1 do
		entries[#entries + 1] = { prompt = prompts[i], hunks = prompts[i].hunks }
	end
	M.pick_prompts({
		entries = entries,
		title = "AI prompts: " .. s.title,
		label = "session " .. s.title,
		map = map,
		back = opts.back,
	})
end

-- Lists every edit of the newest session that ran in the cwd.
function M.edits()
	local s = latest_session()
	if not s then
		return
	end
	G.depth = M.config.depth
	local hunks = session_hunks(s)
	local label = "session " .. s.title
	K.set_scope(label, hunks)
	M.pick_edits({ hunks = hunks, title = "AI edits: " .. s.title, label = label, map = G.map(vim.fn.getcwd(), hunks) })
end

-- Picks a session. Confirming one lists its prompts.
function M.sessions(opts)
	opts = opts or {}
	local cwd = not opts.all and vim.fn.getcwd() or nil
	local sessions = T.sessions({ cwd = cwd, scan = M.config.scan })
	if #sessions == 0 then
		Snacks.notify.warn("No Claude Code session ran in " .. (cwd or "any folder"))
		return
	end
	local items = {}
	for _, s in ipairs(sessions) do
		local where = table.concat(vim.tbl_map(function(c) return vim.fn.fnamemodify(c, ":~") end, s.cwds), ", ")
		items[#items + 1] = {
			text = s.title .. " " .. where,
			session = s,
			preview = {
				text = table.concat({
					"# " .. s.title,
					"",
					"- Session: " .. s.id,
					"- Ran in: " .. where,
					"- Written: " .. os.date("%Y-%m-%d %H:%M", s.mtime),
					"",
					"# Last prompt",
					"",
					s.last_prompt or "",
				}, "\n"),
				ft = "markdown",
			},
		}
	end
	Snacks.picker({
		title = "AI sessions",
		items = items,
		preview = "preview",
		sort = { fields = { "score:desc", "idx" } },
		format = function(item)
			local s = item.session
			return {
				{ os.date("%m-%d %H:%M ", s.mtime), "Comment" },
				{ s.title .. " ", "Normal" },
				{ vim.fn.fnamemodify(s.cwds[1] or s.project, ":~"), "Comment" },
			}
		end,
		confirm = function(picker, item)
			picker:close()
			if item then
				M.prompts({
					session = item.session,
					back = function() M.sessions(opts) end,
				})
			end
		end,
	})
end

-- Picks a commit of HEAD that holds AI edits. Confirming one lists the
-- prompts whose edits it holds.
--
-- The edits come from the newest sessions that ran in the repository,
-- below it, or in a folder that holds it.
function M.commits()
	local root = G.toplevel(vim.fn.getcwd())
	if not root then
		Snacks.notify.warn("Not in a git repository: " .. vim.fn.getcwd())
		return
	end
	G.depth = M.config.depth
	local hunks = {}
	for _, s in ipairs(T.sessions({ cwd = root, ancestors = true, scan = M.config.scan, limit = M.config.sessions })) do
		vim.list_extend(hunks, session_hunks(s))
	end
	local map, commits = G.map(root, hunks)
	local items = {}
	for _, c in ipairs(commits or {}) do
		if #c.hunks > 0 then
			local entries = by_prompt(c.hunks)
			local lines =
				{ "# " .. c.subject, "", c.sha .. ", " .. os.date("%Y-%m-%d %H:%M", c.time), "", "# Prompts", "" }
			for _, e in ipairs(entries) do
				lines[#lines + 1] = ("- %d, %d hunks, %s: %s"):format(
					e.prompt.idx,
					#e.hunks,
					e.prompt.session.title,
					T.summary(e.prompt.text)
				)
			end
			items[#items + 1] = {
				text = c.short .. " " .. c.subject,
				commit = c,
				entries = entries,
				preview = { text = table.concat(lines, "\n"), ft = "markdown" },
			}
		end
	end
	if #items == 0 then
		Snacks.notify.info(("No AI edits found in the last %d commits of %s"):format(M.config.depth, root))
		return
	end

	local function prompts_of(item)
		local c = item.commit
		local label = "commit " .. c.short
		K.set_scope(label, c.hunks)
		M.pick_prompts({
			entries = item.entries,
			title = ("AI prompts in %s %s"):format(c.short, c.subject),
			label = label,
			map = map,
			multi = true,
			back = M.commits,
		})
	end
	Snacks.picker({
		title = "Commits with AI edits",
		items = items,
		preview = "preview",
		sort = { fields = { "score:desc", "idx" } },
		format = function(item)
			local c = item.commit
			return {
				{ c.short .. " ", "Identifier" },
				{ os.date("%m-%d %H:%M ", c.time), "Comment" },
				{ ("%2d prompts %3d hunks "):format(#item.entries, #c.hunks), "Added" },
				{ c.subject, "Normal" },
			}
		end,
		confirm = function(picker, item)
			picker:close()
			if item then
				prompts_of(item)
			end
		end,
		actions = {
			ai_all = function(picker, item)
				if item then
					picker:close()
					local label = "commit " .. item.commit.short
					K.set_scope(label, item.commit.hunks)
					M.pick_edits({
						hunks = item.commit.hunks,
						title = ("AI edits in %s %s"):format(item.commit.short, item.commit.subject),
						label = label,
						map = map,
						back = M.commits,
					})
				end
			end,
		},
		win = {
			input = {
				keys = {
					["<a-a>"] = { "ai_all", mode = { "n", "i" }, desc = "All AI edits of the commit" },
				},
			},
		},
	})
end

-- Gives the marks a scope when none was picked yet: the newest session here.
local function ensure_scope()
	if K.scope then
		return true
	end
	local s = latest_session()
	if s then
		K.scope = { label = "session " .. s.title, hunks = session_hunks(s) }
	end
	return K.scope ~= nil
end

function M.setup(opts)
	M.config = vim.tbl_deep_extend("force", M.config, opts or {})
	K.setup()
	local subcommands = {
		review = function() require("ai_trail.review").open(M.config) end,
		prompts = function() M.prompts() end,
		edits = M.edits,
		commits = M.commits,
		spots = function(args)
			if not args[2] then
				Snacks.notify.error("AiTrail spots: missing the trail file\n" .. require("ai_trail.spots").EXAMPLE)
				return
			end
			require("ai_trail.spots").open(vim.fn.expand(args[2]))
		end,
		sessions = function(args) M.sessions({ all = args[2] == "all" }) end,
		marks = function()
			if ensure_scope() then
				K.toggle()
			end
		end,
		overlay = function()
			if ensure_scope() then
				K.toggle_overlay()
			end
		end,
		compare = function()
			if ensure_scope() then
				M.compare(vim.api.nvim_buf_get_name(0), K.scope.hunks, K.scope.label)
			end
		end,
		next = function() K.jump(true) end,
		prev = function() K.jump(false) end,
	}
	vim.api.nvim_create_user_command("AiTrail", function(cmd)
		local run = subcommands[cmd.fargs[1] or "review"]
		if not run then
			Snacks.notify.error("AiTrail: unknown subcommand " .. cmd.fargs[1])
			return
		end
		run(cmd.fargs)
	end, {
		nargs = "*",
		desc = "Browse Claude Code prompts and the edits they made",
		complete = function(_, line)
			if line:match("^%S+%s+sessions%s+") then
				return { "all" }
			end
			return vim.tbl_keys(subcommands)
		end,
	})
end

return M
