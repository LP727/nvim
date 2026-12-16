-- Brings a hunk to a Claude Code session in the pane beside nvim.
--
-- The hunk is pasted into the session's input box, and that pane takes the
-- focus, so the question is typed right under the code. tmux and kitty are
-- the multiplexers that reach a pane. Without either, a new terminal
-- window starts the session, and the hunk waits in the clipboard.
local T = require("ai_trail.transcript")

local M = {}

-- Pause between two looks at a starting session, in milliseconds.
M.poll_ms = 250

-- The shells a split can sit at, idle, before Claude starts in it.
local SHELLS = { bash = true, zsh = true, fish = true, sh = true, dash = true }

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

-- Returns the text pasted for a hunk: its diff, then where it sits.
--
-- It ends with a line break, so the cursor lands under the code.
function M.text(hunk, line)
	local out = { "About this hunk:", "", "```diff" }
	vim.list_extend(out, vim.split(T.hunk_diff(hunk, vim.fn.fnamemodify(hunk.file, ":t")), "\n"))
	vim.list_extend(out, { "```", "", ("In file: %s at line %d"):format(hunk.file, line), "" })
	return table.concat(out, "\n")
end

-- Runs a command and returns its output, or nil when it fails.
local function run(cmd, stdin)
	local out = vim.system(cmd, { text = true, stdin = stdin }):wait()
	return out.code == 0 and out.stdout or nil
end

-- The program name of a command line, without its path or login dash.
local function program(cmdline)
	local name = ((cmdline or {})[1] or ""):match("([^/]*)$")
	return (name:gsub("^%-", ""))
end

-- tmux, around the pane nvim runs in.
local function tmux()
	local me = vim.env.TMUX_PANE
	return {
		panes = function()
			local list = {}
			local rows = run({ "tmux", "list-panes", "-t", me, "-F", "#{pane_id} #{pane_current_command}" })
			for row in (rows or ""):gmatch("[^\n]+") do
				local id, cmd = row:match("^(%S+) ?(%S*)")
				if id ~= me then
					table.insert(list, { id = id, claude = cmd == "claude", shell = SHELLS[cmd] or false })
				end
			end
			return list
		end,
		paste = function(id, text)
			run({ "tmux", "load-buffer", "-b", "ai-trail", "-" }, text)
			run({ "tmux", "paste-buffer", "-p", "-d", "-b", "ai-trail", "-t", id })
		end,
		focus = function(id) run({ "tmux", "select-pane", "-t", id }) end,
		type = function(id, cmd)
			run({ "tmux", "send-keys", "-t", id, "-l", cmd })
			run({ "tmux", "send-keys", "-t", id, "Enter" })
		end,
		split = function(argv, cwd)
			local cmd = table.concat(argv, " ")
			local out = run({ "tmux", "split-window", "-h", "-P", "-F", "#{pane_id}", "-t", me, "-c", cwd, cmd })
			return out and vim.trim(out)
		end,
		screen = function(id) return run({ "tmux", "capture-pane", "-p", "-t", id }) end,
	}
end

-- kitty, around the window nvim runs in.
local function kitty()
	local me = tonumber(vim.env.KITTY_WINDOW_ID)
	local at = { "kitty", "@" }
	if vim.env.KITTY_LISTEN_ON then
		vim.list_extend(at, { "--to", vim.env.KITTY_LISTEN_ON })
	end
	local function k(args, stdin) return run(vim.list_extend(vim.deepcopy(at), args), stdin) end
	return {
		panes = function()
			local ok, os_windows = pcall(vim.json.decode, k({ "ls" }) or "")
			local list = {}
			-- The windows of the tab that holds nvim, nvim aside.
			for _, os_window in ipairs(ok and os_windows or {}) do
				for _, tab in ipairs(os_window.tabs) do
					local here = vim.iter(tab.windows):any(function(w) return w.id == me end)
					for _, w in ipairs(here and tab.windows or {}) do
						local procs = w.foreground_processes or {}
						if w.id ~= me then
							table.insert(list, {
								id = w.id,
								claude = vim.iter(procs):any(function(p) return program(p.cmdline) == "claude" end),
								shell = SHELLS[program((procs[1] or {}).cmdline)] or false,
							})
						end
					end
				end
			end
			return list
		end,
		paste = function(id, text)
			k({ "send-text", "--match", "id:" .. id, "--stdin", "--bracketed-paste", "enable" }, text)
		end,
		focus = function(id) k({ "focus-window", "--match", "id:" .. id }) end,
		type = function(id, cmd) k({ "send-text", "--match", "id:" .. id, "--stdin" }, cmd .. "\r") end,
		split = function(argv, cwd)
			local args = { "launch", "--type=window", "--location=vsplit", "--next-to", "id:" .. me, "--cwd", cwd }
			local out = k(vim.list_extend(args, argv))
			return out and tonumber(vim.trim(out))
		end,
		screen = function(id) return k({ "get-text", "--match", "id:" .. id }) end,
	}
end

-- Returns the multiplexer around nvim, or nil.
function M.mux()
	if vim.env.TMUX and vim.env.TMUX_PANE then
		return tmux()
	end
	if vim.env.KITTY_WINDOW_ID and vim.fn.executable("kitty") == 1 then
		return kitty()
	end
end

-- Starts Claude in a new terminal window, in root. Returns false without one.
--
-- Claude runs from a shell, which stays open when Claude exits. kitty comes
-- first, also when x-terminal-emulator leads to it, and opens at 120 by
-- 40 cells. Any other x-terminal-emulator takes the command after -e.
local function new_window(argv, root)
	local shell = { "sh", "-c", 'cd "$0" && "$@"; exec "${SHELL:-sh}"', root }
	local kitty_path = vim.fn.exepath("kitty")
	local x = vim.fn.exepath("x-terminal-emulator")
	if kitty_path == "" and x ~= "" and vim.fn.resolve(x):match("/kitty$") then
		kitty_path = vim.fn.resolve(x)
	end
	if kitty_path ~= "" then
		local cmd = { kitty_path, "--detach", "-o", "remember_window_size=no" }
		vim.list_extend(cmd, { "-o", "initial_window_width=120c", "-o", "initial_window_height=40c" })
		vim.system(vim.list_extend(vim.list_extend(cmd, shell), argv))
		return true
	end
	if x ~= "" then
		vim.system(vim.list_extend(vim.list_extend({ x, "-e" }, shell), argv))
		return true
	end
	return false
end

-- Calls done once a starting session's screen stops changing.
--
-- The screen must change once, then stay the same for four looks. After
-- sixty looks, done runs anyway.
local function when_ready(mux, id, done)
	local timer = assert(vim.uv.new_timer())
	local last, quiet, looks, seen = nil, 0, 0, false
	timer:start(
		M.poll_ms,
		M.poll_ms,
		vim.schedule_wrap(function()
			local screen = mux.screen(id)
			looks = looks + 1
			if screen ~= last then
				seen = seen or last ~= nil
				last, quiet = screen, 0
			else
				quiet = quiet + 1
			end
			if (seen and quiet >= 4) or looks >= 60 then
				timer:stop()
				timer:close()
				done()
			end
		end)
	)
end

-- Pastes a hunk into the Claude session beside nvim, and focuses it.
--
-- A pane that runs Claude takes it. Without one, Claude starts in a split
-- at an idle shell, or in a new split on nvim's right. Without tmux or
-- kitty to reach, a new terminal window starts Claude. The text also goes
-- to the unnamed register and the clipboard.
function M.bring(hunk, line, root)
	local text = M.text(hunk, line)
	vim.fn.setreg('"', text)
	pcall(vim.fn.setreg, "+", text)
	if vim.fn.executable("claude") == 0 then
		Snacks.notify.warn("Claude Code is not installed. The hunk is in the clipboard.")
		return false
	end
	local target = M.choose(M.active(), hunk, root)
	local argv = target and { "claude", "attach", target.id } or { "claude" }
	if target then
		require("ai_trail.link").remember(target.sessionId)
	end

	local mux = M.mux()
	local panes = mux and mux.panes() or {}
	local claude = vim.iter(panes):find(function(p) return p.claude end)
	if claude then
		mux.paste(claude.id, text)
		mux.focus(claude.id)
		return true
	end
	local id
	local shell = vim.iter(panes):find(function(p) return p.shell end)
	if shell then
		mux.type(shell.id, table.concat(argv, " "))
		id = shell.id
	elseif mux then
		id = mux.split(argv, root)
	end
	if not id then
		if not new_window(argv, root) then
			Snacks.notify.warn("No terminal to start Claude in. The hunk is in the clipboard.")
			return false
		end
		Snacks.notify.info("Claude starts in a new terminal window. The hunk is in the clipboard.")
		return true
	end
	when_ready(mux, id, function()
		mux.paste(id, text)
		mux.focus(id)
	end)
	return true
end

return M
