-- Checks trails: reading them, placing spots, showing them in the review.
local Spots = require("ai_trail.spots")
local R = require("ai_trail.review")
local K = require("ai_trail.marks")

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. "/src", "p")
local function write(name, lines)
	vim.fn.writefile(lines, dir .. "/" .. name)
	return dir .. "/" .. name
end

check(
	"a missing file is not a trail",
	select(2, Spots.read(dir .. "/none.json")):find("cannot read", 1, true) ~= nil,
	true
)
write("bad.json", { "{" })
check("bad JSON is not a trail", select(2, Spots.read(dir .. "/bad.json")):find("not JSON", 1, true) ~= nil, true)
write("empty.json", { '{"root": "/r", "spots": []}' })
check("a trail needs spots", select(2, Spots.read(dir .. "/empty.json")), "trail: needs root and at least one spot")
write("nostart.json", { '{"root": "/r", "spots": [{"file": "a.c"}]}' })
check("a spot needs a start", select(2, Spots.read(dir .. "/nostart.json")), "trail: spot 1 needs file and start")

local lines = { "// header", "", "void boot(void)", "{", "    clock();", "}" }
local h = Spots.hunk({ file = "src/boot.c", start = 1, ["end"] = 4, text = "void boot(void)", note = "n" }, dir, lines)
check("a spot follows its text", { h.new_start, h.new_lines }, { 3, 4 })
check("a spot's lines are its range", h.lines, { "+void boot(void)", "+{", "+    clock();", "+}" })
check("a relative file sits under the root", h.file, dir .. "/src/boot.c")
check(
	"a spot past the end stops at the last line",
	Spots.hunk({ file = "x", start = 5, ["end"] = 99 }, dir, lines).new_lines,
	2
)
check("a spot in a missing file is dropped", Spots.hunk({ file = "x", start = 1 }, dir, nil), nil)

-- Opening a trail shows the spots in the review, in the trail's order.
write("src/boot.c", lines)
write("src/a.c", { "int a_value;", "int b_value;" })
local trail = write("trail.json", {
	vim.json.encode({
		title = "Boot",
		root = dir,
		session = "s-id",
		spots = {
			{ file = "src/boot.c", start = 3, ["end"] = 6, text = "void boot(void)", note = "Waits for the clock" },
			{ file = "src/a.c", start = 1, ["end"] = 1, text = "int a_value;", note = "First" },
		},
	}),
})
Spots.open(trail)
local s = R.state
check("the review opens on the trail", s ~= nil, true)
check("files follow the trail's order", s.files, { dir .. "/src/boot.c", dir .. "/src/a.c" })
check("the first spot is marked", K.placed[vim.api.nvim_get_current_buf()][1].start, 3)
local notes = {}
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().ai_trail, 0, -1, { details = true })) do
	if m[4].virt_lines then
		notes[#notes + 1] = m[4].virt_lines[1][1][1]
	end
end
check("the note sits above the spot", notes, { "▶ Waits for the clock" })
check("the tree counts spots", vim.api.nvim_buf_get_lines(s.tree_buf, 0, -1, false), {
	"▾ src/",
	"    a.c  1 spot",
	"    boot.c  1 spot",
})
check("a spot remembers the trail's session", s.hunks[1].prompt.session.id, "s-id")
R.close()

-- The opener script explains a bad call.
local script = vim.fn.fnamemodify("bin/ai-trail-open", ":p")
local out = vim.system({ script }, { text = true }):wait()
check(
	"the script needs a trail",
	{ out.code, out.stderr:match("^error: missing the trail file\nexample: ") ~= nil },
	{ 2, true }
)
out = vim.system({ script, dir .. "/empty.json" }, { text = true }):wait()
check("the script shows the trail format", out.stderr:find('"spots": [{"file"', 1, true) ~= nil, true)

-- With no nvim running, the script starts one in the split next to the focused
-- one, when that split sits at a shell. Fake tmux and kitty log what they get.
local fake = dir .. "/fake"
vim.fn.mkdir(fake .. "/bin", "p")
vim.fn.mkdir(fake .. "/run", "p")
local log = fake .. "/log"
vim.fn.writefile({
	"#!/bin/sh",
	'case "$1" in',
	'list-clients) [ -n "$FAKE_PANES" ] && echo "1 /dev/pts/1" ;;',
	"display-message) echo @1 ;;",
	'list-panes) printf "$FAKE_PANES" ;;',
	'send-keys) echo "tmux $*" >>"$FAKE_LOG" ;;',
	"esac",
}, fake .. "/bin/tmux")
vim.fn.writefile({
	"#!/bin/sh",
	'case "$*" in',
	'*" ls") cat "$FAKE_KITTY_LS" ;;',
	'*send-text*) echo "kitty $4 $5 $6" >>"$FAKE_LOG" ;;',
	'--detach*) echo "kitty window" >>"$FAKE_LOG" ;;',
	"esac",
}, fake .. "/bin/kitty")
vim.fn.setfperm(fake .. "/bin/tmux", "rwxr-xr-x")
vim.fn.setfperm(fake .. "/bin/kitty", "rwxr-xr-x")
local ls = write("kitty-ls.json", {
	vim.json.encode({
		{
			is_active = true,
			tabs = {
				{
					is_active = true,
					windows = {
						{ id = 1, is_active = true, foreground_processes = { { cmdline = { "claude" } } } },
						{ id = 2, is_active = false, foreground_processes = { { cmdline = { "-zsh" } } } },
					},
				},
			},
		},
	}),
})
local trail = write("trail.json", { vim.json.encode({ root = "/r", spots = { { file = "a.c", start = 1 } } }) })
local launch = ("nvim -c 'cd /r' -c 'AiTrail spots %s'"):format(trail)
for _, case in ipairs({
	{
		"a tmux split at a shell",
		"1 %%1 claude\\n0 %%2 zsh\\n",
		false,
		{ "tmux send-keys -t %2 -l " .. launch, "tmux send-keys -t %2 Enter" },
	},
	{ "a tmux split running a program", "1 %%1 claude\\n0 %%2 vim\\n", false, { "kitty window" } },
	{ "a kitty split at a shell", "", true, { "kitty send-text --match id:2" } },
}) do
	local name, panes, kitty, want = case[1], case[2], case[3], case[4]
	vim.fn.delete(log)
	vim.fn.delete(fake .. "/run/kitty-1")
	if kitty then
		vim.fn.writefile({}, fake .. "/run/kitty-1")
	end
	vim.system({ script, trail }, {
		text = true,
		env = {
			PATH = fake .. "/bin:" .. vim.env.PATH,
			XDG_RUNTIME_DIR = fake .. "/run",
			FAKE_LOG = log,
			FAKE_PANES = panes,
			FAKE_KITTY_LS = ls,
		},
	}):wait()
	check(name, vim.fn.filereadable(log) == 1 and vim.fn.readfile(log) or {}, want)
end
vim.fn.delete(dir, "rf")
