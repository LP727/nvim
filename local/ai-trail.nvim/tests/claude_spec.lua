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

local t = Claude.template(hunk, 3)
check("template opens with the hunk", t[1], "About this hunk:")
check("template holds the diff", vim.list_contains(t, "+new"), true)
check("template names the file and line", vim.list_contains(t, "In file: /r/src/a.c at line 3"), true)
check("template ends with the question", t[#t], "I'd like to ask: ")

-- Without the claude command, send keeps the question in the clipboard.
local path = vim.env.PATH
vim.env.PATH = ""
local said
local warn = Snacks.notify.warn
Snacks.notify.warn = function(m) said = m end
check("send without claude does not open a terminal", Claude.send("question", nil, "/tmp"), false)
check("send without claude says so", said and said:find("not installed", 1, true) ~= nil, true)
check("the question stays in the unnamed register", vim.fn.getreg('"'), "question")
Snacks.notify.warn = warn
vim.env.PATH = path
