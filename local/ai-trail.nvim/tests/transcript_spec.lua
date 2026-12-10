-- Checks the transcript parser against a synthetic transcript.
--
-- Run from the plugin folder: nvim -l tests/transcript_spec.lua
vim.opt.rtp:prepend(".")
local T = require("ai_trail.transcript")

local failures = 0
local function check(name, got, want)
	if not vim.deep_equal(got, want) then
		failures = failures + 1
		print(("FAIL %s\n  got:  %s\n  want: %s"):format(name, vim.inspect(got), vim.inspect(want)))
	end
end

local fixture = "tests/fixture.jsonl"
local prompts = T.parse(fixture)

check("typed prompts only", #prompts, 2)
check("first prompt text", prompts[1].text, "Add a greeting")
check("answer collected", prompts[1].answer, { "Adding it." })
check("created file is one hunk", #prompts[1].hunks, 1)
check("created hunk lines", prompts[1].hunks[1].lines, { "+local M = {}", "+return M" })
check("edit after a notification stays on its prompt", #prompts[2].hunks, 1)
check("failed tool result adds nothing", #prompts[2].hunks, 1)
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

check("diff header", vim.split(T.hunk_diff(h, "hello.lua"), "\n")[4], "@@ -1,2 +1,3 @@")
check("created diff header", vim.split(T.hunk_diff(prompts[1].hunks[1], "hello.lua"), "\n")[2], "--- /dev/null")

check("encode", T.encode("/home/u/board_sw/.claude"), "-home-u-board-sw--claude")
local s = T.describe({ file = fixture })
check("title", s.title, "Fixture session")
check("cwds include relocation", s.cwds, { "/work/repo", "/work/repo/.claude/worktrees/feat" })
check("matches own folder", T.matches(s, "/work/repo"), true)
check("matches worktree", T.matches(s, "/work/repo/.claude/worktrees/feat"), true)
check("no prefix match on sibling", T.matches(s, "/work/rep"), false)

vim.env.TZ = "UTC"
check("local time", T.local_time("2026-03-01T12:05:00.000Z"):sub(1, 5), "03-01")

if failures > 0 then
	print(failures .. " failed")
	os.exit(1)
end
print("all passed")
