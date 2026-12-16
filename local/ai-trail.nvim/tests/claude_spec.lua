-- Checks which session gets a question, and the question template.
local Claude = require("ai_trail.claude")

local hunk = {
	file = "/r/src/a.c",
	prompt = { session = { id = "made" } },
	old_start = 3,
	old_lines = 1,
	new_start = 3,
	new_lines = 1,
	lines = { "-old", "+new" },
}
local sessions = {
	{ id = "x", sessionId = "other", cwd = "/elsewhere", status = "idle" },
	{ id = "y", sessionId = "busy-here", cwd = "/r/.claude/worktrees/w", status = "busy" },
	{ id = "z", sessionId = "idle-here", cwd = "/r", status = "idle" },
}
check("an idle session in the repo", Claude.choose(sessions, hunk, "/r").id, "z")
check("a busy one when none is idle", Claude.choose({ sessions[1], sessions[2] }, hunk, "/r").id, "y")
check("nothing in the repo", Claude.choose({ sessions[1] }, hunk, "/r"), nil)
table.insert(sessions, { id = "m", sessionId = "made", cwd = "/elsewhere", status = "busy" })
check("the session that made the hunk first", Claude.choose(sessions, hunk, "/r").id, "m")
check(
	"a sibling folder is not the repo",
	Claude.choose({ { id = "s", cwd = "/rr", status = "idle" } }, hunk, "/r"),
	nil
)

local text = Claude.text(hunk, 3)
check("the text opens with the hunk", vim.startswith(text, "About this hunk:\n"), true)
check("the text holds the diff", text:find("\n+new\n", 1, true) ~= nil, true)
check("the text ends under the file and line", vim.endswith(text, "In file: /r/src/a.c at line 3\n"), true)

-- bring() finds the pane through tmux or kitty. A stub of vim.system logs
-- each call, with its stdin, and answers from the scenario.
local system, executable, exepath, resolve = vim.system, vim.fn.executable, vim.fn.exepath, vim.fn.resolve
local saved = { "TMUX", "TMUX_PANE", "KITTY_WINDOW_ID", "KITTY_LISTEN_ON" }
for i, name in ipairs(saved) do
	saved[i] = { name, vim.env[name] }
end
local calls, answers, screens
vim.system = function(cmd, opts)
	local line = table.concat(cmd, " ")
	table.insert(calls, opts and opts.stdin and (line .. " <" .. opts.stdin:sub(1, 15)) or line)
	local out = "[]"
	if line:find("get-text", 1, true) or line:find("capture-pane", 1, true) then
		screens = screens + 1
		out = screens == 1 and "starting" or "ready"
	else
		for pattern, answer in pairs(answers) do
			if line:find(pattern, 1, true) then
				out = answer
			end
		end
	end
	return { wait = function() return { code = 0, stdout = out } end }
end
vim.fn.executable = function() return 1 end
local exe
vim.fn.exepath = function(name) return exe[name] or "" end
vim.fn.resolve = function(path) return exe[path] or path end
Claude.poll_ms = 1
local function windows(list) return vim.json.encode({ { tabs = { { windows = list } } } }) end
local nvim = { id = 1, foreground_processes = { { cmdline = { "nvim" } } } }
local function pane(id, cmd) return { id = id, foreground_processes = { { cmdline = { cmd } } } } end
local paste = "send-text --match id:%d --stdin --bracketed-paste enable <About this hunk"
for _, case in ipairs({
	{
		"a kitty window that runs claude",
		{ KITTY_WINDOW_ID = "1" },
		{ [" ls"] = windows({ nvim, pane(2, "claude") }) },
		{ "kitty @ ls", "kitty @ " .. paste:format(2), "kitty @ focus-window --match id:2" },
	},
	{
		"a kitty split at a shell",
		{ KITTY_WINDOW_ID = "1" },
		{ [" ls"] = windows({ nvim, pane(2, "-zsh") }) },
		{
			"kitty @ ls",
			"kitty @ send-text --match id:2 --stdin <claude\r",
			"kitty @ get-text --match id:2",
			"kitty @ " .. paste:format(2),
			"kitty @ focus-window --match id:2",
		},
	},
	{
		"kitty with nvim alone",
		{ KITTY_WINDOW_ID = "1", KITTY_LISTEN_ON = "unix:/k" },
		{ [" ls"] = windows({ nvim }), [" launch "] = "7\n" },
		{
			"kitty @ --to unix:/k ls",
			"kitty @ --to unix:/k launch --type=window --location=vsplit --next-to id:1 --cwd /r claude",
			"kitty @ --to unix:/k get-text --match id:7",
			"kitty @ --to unix:/k " .. paste:format(7),
			"kitty @ --to unix:/k focus-window --match id:7",
		},
	},
	{
		"a tmux pane that runs claude",
		{ TMUX = "/t", TMUX_PANE = "%1" },
		{ ["list-panes"] = "%1 nvim\n%2 claude\n" },
		{
			"tmux list-panes -t %1 -F #{pane_id} #{pane_current_command}",
			"tmux load-buffer -b ai-trail - <About this hunk",
			"tmux paste-buffer -p -d -b ai-trail -t %2",
			"tmux select-pane -t %2",
		},
	},
	{
		"a new kitty window",
		{},
		{},
		{
			'/k/kitty --detach -o remember_window_size=no -o initial_window_width=120c -o initial_window_height=40c sh -c cd "$0" && "$@"; exec "${SHELL:-sh}" /r claude',
		},
		{ kitty = "/k/kitty" },
	},
	{
		"x-terminal-emulator that leads to kitty",
		{},
		{},
		{
			'/k/kitty --detach -o remember_window_size=no -o initial_window_width=120c -o initial_window_height=40c sh -c cd "$0" && "$@"; exec "${SHELL:-sh}" /r claude',
		},
		{ ["x-terminal-emulator"] = "/x", ["/x"] = "/k/kitty" },
	},
	{
		"another x-terminal-emulator",
		{},
		{},
		{ '/x -e sh -c cd "$0" && "$@"; exec "${SHELL:-sh}" /r claude' },
		{ ["x-terminal-emulator"] = "/x" },
	},
}) do
	local name, env, scenario, want = case[1], case[2], case[3], case[4]
	exe = case[5] or {}
	for _, s in ipairs(saved) do
		vim.env[s[1]] = env[s[1]]
	end
	calls, answers, screens = {}, scenario, 0
	Claude.bring(hunk, 3, "/r")
	vim.wait(1000, function() return calls[#calls] == want[#want] end)
	-- The first call lists the sessions. A repeated look at the screen counts once.
	local got = {}
	for _, c in ipairs(vim.list_slice(calls, 2)) do
		if c ~= got[#got] then
			table.insert(got, c)
		end
	end
	check(name, got, want)
end
for _, s in ipairs(saved) do
	vim.env[s[1]] = s[2]
end

-- Sending to a known session links that session to this nvim.
local link_dir = vim.fn.tempname()
local runtime = vim.env.XDG_RUNTIME_DIR
vim.env.XDG_RUNTIME_DIR = link_dir
calls, screens, exe = {}, 0, { kitty = "/k/kitty" }
answers = { ["agents --json"] = vim.json.encode({ { id = "m", sessionId = "made", cwd = "/r", status = "idle" } }) }
Claude.bring(hunk, 3, "/r")
vim.env.XDG_RUNTIME_DIR = runtime
check(
	"bring links the session to this nvim",
	vim.fn.readfile(link_dir .. "/ai-trail/sessions/made"),
	{ vim.v.servername }
)
check("bring attaches to that session", calls[#calls]:find("claude attach m", 1, true) ~= nil, true)
vim.fn.delete(link_dir, "rf")

-- Without the claude command, bring keeps the hunk in the clipboard.
vim.fn.executable = function() return 0 end
local said
local warn = Snacks.notify.warn
Snacks.notify.warn = function(m) said = m end
calls = {}
check("bring without claude starts nothing", Claude.bring(hunk, 3, "/r"), false)
check("bring without claude says so", said and said:find("not installed", 1, true) ~= nil, true)
check("the hunk stays in the unnamed register", vim.fn.getreg('"'), text)
Snacks.notify.warn = warn
vim.system, vim.fn.executable, vim.fn.exepath, vim.fn.resolve = system, executable, exepath, resolve
