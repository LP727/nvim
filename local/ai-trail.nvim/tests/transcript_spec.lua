-- Checks the transcript parser against a synthetic transcript.
local T = require("ai_trail.transcript")

local fixture = "tests/fixture.jsonl"
local prompts = T.parse(fixture)

check("typed prompts only, no compaction summary", #prompts, 2)
check("first prompt text", prompts[1].text, "Add a greeting")
check("answer collected", prompts[1].answer, { "Adding it." })
check("created file is one hunk", #prompts[1].hunks, 1)
check("created hunk lines", prompts[1].hunks[1].lines, { "+local M = {}", "+}", "+return M" })
check("edit after a notification stays on its prompt", #prompts[2].hunks, 1)
check("failed tool result adds nothing", #prompts[2].edits, 1)
check("hunk time is the result time", prompts[2].hunks[1].time, "2026-03-01T12:06:00.000Z")
check("hunk points to its prompt", prompts[2].hunks[1].prompt == prompts[2], true)
check("command summary", T.summary(prompts[2].text), "/review hello.lua")
check("pasted summary", T.summary('see <pasted_content id="1">a\nb</pasted_content> ok'), "see [pasted] ok")

local h = prompts[2].hunks[1]
check("first change", T.first_change(h), 2)
check("anchor", { T.anchor(h) }, { 'function M.greet() return "hi" end', 2 })
check("stat", { T.stat(h) }, { 1, 1 })

local now = { "-- header", "local M = {}", "", 'function M.greet() return "hi" end', "return M" }
check("locate moved line", { T.locate(now, h) }, { 4, true })
check("locate reverted line", { T.locate({ "local M = {}", "return M" }, h) }, { 2, false })
check("locate unreadable file", { T.locate(nil, h) }, { 2, false })

check("diff header", vim.split(T.hunk_diff(h, "hello.lua"), "\n")[4], "@@ -1,3 +1,3 @@")
check("created diff header", vim.split(T.hunk_diff(prompts[1].hunks[1], "hello.lua"), "\n")[2], "--- /dev/null")

-- Before and after.
local created, edited = prompts[1].edits[1], prompts[2].edits[1]
check("before a created file", T.before(created), {})
check("after a created file", T.after(created), { "local M = {}", "}", "return M" })
check("before an edit", T.before(edited), { "local M = {}", "}", "return M" })
check("after an edit", T.after(edited), { "local M = {}", 'function M.greet() return "hi" end', "return M" })
check("before without a copy", T.before({ hunks = {} }), nil)
check(
	"apply an insertion after a line",
	T.apply({ "a", "b" }, { { oldStart = 1, oldLines = 0, lines = { "+x" } } }),
	{ "a", "x", "b" }
)
check(
	"apply two hunks",
	T.apply({ "a", "b", "c", "d" }, {
		{ oldStart = 1, oldLines = 1, lines = { "-a", "+A" } },
		{ oldStart = 4, oldLines = 1, lines = { "-d" } },
	}),
	{ "A", "b", "c" }
)

-- Placing a hunk for highlighting.
local place = T.place(now, h)
check("place start", place.start, 4)
check("place added rows", place.added, { 4 })
check("place removed lines go above the next line", place.removed, { { row = 5, lines = { "}" } } })
check("place a reverted hunk", T.place({ "local M = {}", "}", "return M" }, h), nil)
local deletion = { new_start = 2, lines = { " keep this", "-drop this", " and this" } }
check("place a deletion by its context", T.place({ "top", "keep this", "and this" }, deletion).removed[1].row, 3)
check("place a deletion whose context moved", T.place({ "top", "other", "lines" }, deletion), nil)

-- Sessions.
check("encode", T.encode("/home/u/board_sw/.claude"), "-home-u-board-sw--claude")
local s = T.describe({ file = fixture })
check("title", s.title, "Fixture session")
check("cwds include relocation", s.cwds, { "/work/repo", "/work/repo/.claude/worktrees/feat" })
check("matches own folder", T.matches(s, "/work/repo"), true)
check("matches worktree", T.matches(s, "/work/repo/.claude/worktrees/feat"), true)
check("no prefix match on sibling", T.matches(s, "/work/rep"), false)
check("a session above the folder needs ancestors", T.matches(s, "/work/repo/sub/dir"), false)
check("ancestor match", T.matches({ cwds = { "/work" }, project = "x" }, "/work/repo", true), true)
check("no ancestor match by default", T.matches({ cwds = { "/work" }, project = "x" }, "/work/repo"), false)

check("load caches", T.load(s) == T.load(s), true)
check("load links the session", T.load(s)[1].session == s, true)
check("epoch", T.epoch("1970-01-02T00:00:01.000Z"), 86401)
check("epoch leap year", T.epoch("2024-03-01T00:00:00Z") - T.epoch("2024-02-28T00:00:00Z"), 2 * 86400)
