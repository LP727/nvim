-- Pickers that lead from a Claude Code prompt to the code it changed.
--
-- Sessions lead to prompts, prompts lead to edits, edits open the file.
local T = require("ai_trail.transcript")

local M = {}

M.config = {
	-- How many of the most recent transcripts are opened to find sessions.
	scan = 300,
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

local function prompt_markdown(p)
	local out = { ("# Prompt %d, %s"):format(p.idx, T.local_time(p.time)), "", p.text, "" }
	if #p.answer > 0 then
		vim.list_extend(out, { "# Answer", "", table.concat(p.answer, "\n\n"), "" })
	end
	if #p.hunks > 0 then
		vim.list_extend(out, { "# Edits", "" })
		for _, h in ipairs(p.hunks) do
			local add, del = T.stat(h)
			out[#out + 1] = ("- %s:%d +%d -%d"):format(rel(h.file), T.first_change(h), add, del)
		end
	end
	return table.concat(out, "\n")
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
				M.prompts({ session = item.session })
			end
		end,
	})
end

local function latest_session()
	local s = T.sessions({ cwd = vim.fn.getcwd(), scan = M.config.scan, limit = 1 })[1]
	if not s then
		Snacks.notify.warn("No Claude Code session ran in " .. vim.fn.getcwd() .. ", pick one")
		M.sessions({ all = true })
	end
	return s
end

-- Picks a prompt of a session, newest first. Confirming one lists its edits.
--
-- opts.session defaults to the newest session that ran in the cwd.
function M.prompts(opts)
	opts = opts or {}
	local s = opts.session or latest_session()
	if not s then
		return
	end
	local prompts = T.parse(s.file)
	local items = {}
	for i = #prompts, 1, -1 do
		local p = prompts[i]
		items[#items + 1] = {
			text = p.text,
			prompt = p,
			preview = { text = prompt_markdown(p), ft = "markdown" },
		}
	end
	Snacks.picker({
		title = "AI prompts: " .. s.title,
		items = items,
		preview = "preview",
		sort = { fields = { "score:desc", "idx" } },
		format = function(item)
			local p = item.prompt
			local n = #p.hunks
			return {
				{ ("%3d "):format(p.idx), "Number" },
				{ T.local_time(p.time) .. " ", "Comment" },
				{ n > 0 and ("%3d edits "):format(n) or "          ", n > 0 and "DiffAdd" or "Comment" },
				{ T.summary(p.text), "Normal" },
			}
		end,
		confirm = function(picker, item)
			picker:close()
			if item then
				M.edits({ session = s, prompt = item.prompt.idx })
			end
		end,
		actions = {
			all_edits = function(picker)
				picker:close()
				M.edits({ session = s })
			end,
			sessions = function(picker)
				picker:close()
				M.sessions()
			end,
		},
		win = {
			input = {
				keys = {
					["<c-a>"] = { "all_edits", mode = { "n", "i" }, desc = "All edits of the session" },
					["<c-s>"] = { "sessions", mode = { "n", "i" }, desc = "Pick another session" },
				},
			},
		},
	})
end

-- Picks an edit, one item per hunk, newest prompt first.
--
-- opts.prompt keeps the edits of one prompt. Without it, the list holds
-- every edit of the session.
function M.edits(opts)
	opts = opts or {}
	local s = opts.session or latest_session()
	if not s then
		return
	end
	local prompts = T.parse(s.file)
	local items, cache = {}, {}
	for i = #prompts, 1, -1 do
		local p = prompts[i]
		if not opts.prompt or p.idx == opts.prompt then
			for _, h in ipairs(p.hunks) do
				local lines = file_lines(h.file, cache)
				local line, found = T.locate(lines, h)
				local add, del = T.stat(h)
				items[#items + 1] = {
					text = ("%d %s %s %s"):format(p.idx, rel(h.file), T.anchor(h) or "", T.summary(p.text)),
					file = h.file,
					pos = { line, 0 },
					diff = T.hunk_diff(h, rel(h.file)),
					prompt = p,
					add = add,
					del = del,
					found = found,
					gone = lines == nil,
				}
			end
		end
	end
	if #items == 0 then
		Snacks.notify.info("No edits recorded for this prompt")
		return opts.prompt and M.prompts({ session = s })
	end

	local title = opts.prompt
			and ("AI edits of prompt %d: %s"):format(opts.prompt, T.summary(prompts[opts.prompt].text))
		or ("AI edits: " .. s.title)
	Snacks.picker({
		title = title,
		items = items,
		preview = "diff",
		sort = { fields = { "score:desc", "idx" } },
		format = function(item)
			local ret = {
				{ ("%3d "):format(item.prompt.idx), "Number" },
				{ ("%s:%d "):format(rel(item.file), item.pos[1]), "Directory" },
				{ ("+%d "):format(item.add), "DiffAdd" },
				{ ("-%d "):format(item.del), "DiffDelete" },
			}
			if item.gone then
				ret[#ret + 1] = { "file gone ", "WarningMsg" }
			elseif not item.found then
				-- The added text is not in the file: the line is a guess.
				ret[#ret + 1] = { "moved or reverted ", "WarningMsg" }
			end
			if not opts.prompt then
				ret[#ret + 1] = { T.summary(item.prompt.text), "Comment" }
			end
			return ret
		end,
		confirm = M.config.open,
		actions = {
			back = function(picker)
				picker:close()
				M.prompts({ session = s })
			end,
		},
		win = {
			input = {
				keys = {
					["<c-b>"] = { "back", mode = { "n", "i" }, desc = "Back to the prompts" },
				},
			},
		},
	})
end

function M.setup(opts)
	M.config = vim.tbl_deep_extend("force", M.config, opts or {})
	local subcommands = {
		prompts = function() M.prompts() end,
		edits = function() M.edits() end,
		sessions = function(args) M.sessions({ all = args[2] == "all" }) end,
	}
	vim.api.nvim_create_user_command("AiTrail", function(cmd)
		local run = subcommands[cmd.fargs[1] or "prompts"]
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
