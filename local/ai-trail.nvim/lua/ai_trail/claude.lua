-- Sends a question about a hunk to a Claude Code session.
--
-- The question is written in a float, then pasted into the input box of
-- a session opened in a vertical split terminal. Enter there submits it.
local T = require("ai_trail.transcript")

local M = {}

-- Lists the active sessions, as `claude agents --json` reports them.
function M.active()
	local ok, out = pcall(function() return vim.system({ "claude", "agents", "--json" }, { text = true }):wait() end)
	if not ok or out.code ~= 0 then
		return {}
	end
	local ok_json, list = pcall(vim.json.decode, out.stdout, { luanil = { object = true, array = true } })
	return ok_json and type(list) == "table" and list or {}
end

-- Picks the session to ask, or nil for a new one.
--
-- The session that made the hunk comes first. Then any session that runs
-- in the repository, idle ones before busy ones.
function M.choose(sessions, hunk, root)
	local made_by = hunk.prompt and hunk.prompt.session and hunk.prompt.session.id
	for _, s in ipairs(sessions) do
		if made_by and s.sessionId == made_by then
			return s
		end
	end
	local busy
	for _, s in ipairs(sessions) do
		local cwd = s.cwd or ""
		if root and (cwd == root or cwd:sub(1, #root + 1) == root .. "/") then
			if s.status == "idle" then
				return s
			end
			busy = busy or s
		end
	end
	return busy
end

-- Returns the lines of the question template for a hunk.
function M.template(hunk, line)
	local out = { "About this hunk:", "", "```diff" }
	vim.list_extend(out, vim.split(T.hunk_diff(hunk, vim.fn.fnamemodify(hunk.file, ":t")), "\n"))
	vim.list_extend(out, { "```", "", ("In file: %s at line %d"):format(hunk.file, line), "", "I'd like to ask: " })
	return out
end

-- Waits for a terminal to go quiet, then pastes text into it.
--
-- The TUI is ready once its output stops changing for a second. Bracketed
-- paste keeps the newlines from submitting the prompt.
local function paste_when_ready(buf, job, text)
	local timer = assert(vim.uv.new_timer())
	local last, quiet, waited, seen = -1, 0, 0, false
	timer:start(
		250,
		250,
		vim.schedule_wrap(function()
			if not vim.api.nvim_buf_is_valid(buf) then
				timer:close()
				return
			end
			local tick = vim.api.nvim_buf_get_changedtick(buf)
			if tick ~= last then
				seen = seen or last ~= -1
				last, quiet = tick, 0
			else
				quiet = quiet + 1
			end
			waited = waited + 250
			if (seen and quiet >= 4) or waited >= 15000 then
				timer:stop()
				timer:close()
				vim.fn.chansend(job, "\27[200~" .. text .. "\27[201~")
			end
		end)
	)
end

-- Opens the session in a vertical split terminal and pastes the text.
--
-- The text also goes to the unnamed register and the clipboard, in case
-- the paste lands early.
function M.send(text, target, cwd)
	vim.fn.setreg('"', text)
	local where = 'register " (paste it with p)'
	if vim.fn.has("clipboard") == 1 and pcall(vim.fn.setreg, "+", text) then
		where = "clipboard"
	end
	if vim.fn.executable("claude") == 0 then
		Snacks.notify.warn("Claude Code is not installed. The question is in the " .. where .. ".")
		return false
	end
	vim.cmd("botright vnew")
	local buf = vim.api.nvim_get_current_buf()
	local cmd = target and { "claude", "attach", target.id } or { "claude" }
	local job = vim.fn.jobstart(cmd, { term = true, cwd = cwd })
	if job <= 0 then
		Snacks.notify.error("Could not start " .. table.concat(cmd, " "))
		return false
	end
	paste_when_ready(buf, job, text)
	vim.cmd("startinsert")
	Snacks.notify.info("The question is pasted once Claude is ready. Press Enter there to send it.")
	return true
end

-- Opens the question float for a hunk.
--
-- <C-s> sends it. q or <Esc> in normal mode closes it.
function M.compose(hunk, line, root)
	local target = M.choose(M.active(), hunk, root)
	local lines = M.template(hunk, line)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].filetype = "markdown"
	vim.bo[buf].bufhidden = "wipe"

	local width = math.min(110, vim.o.columns - 6)
	local height = math.min(#lines + 2, vim.o.lines - 6)
	local to = target and ("%s (%s)"):format(target.name or target.id, target.status or "?") or "a new session"
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		row = math.floor((vim.o.lines - height) / 2),
		col = math.floor((vim.o.columns - width) / 2),
		width = width,
		height = height,
		border = "rounded",
		title = " To Claude: " .. to .. " ",
		footer = " <C-s> send   q close ",
		footer_pos = "center",
	})
	vim.api.nvim_win_set_cursor(win, { #lines, #lines[#lines] })
	vim.cmd("startinsert!")

	local function close()
		if vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_close(win, true)
		end
	end
	local function send()
		local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
		vim.cmd("stopinsert")
		close()
		M.send(text, target, root)
	end
	vim.keymap.set({ "n", "i" }, "<C-s>", send, { buffer = buf, desc = "Send to Claude" })
	vim.keymap.set("n", "q", close, { buffer = buf })
	vim.keymap.set("n", "<Esc>", close, { buffer = buf })
end

return M
