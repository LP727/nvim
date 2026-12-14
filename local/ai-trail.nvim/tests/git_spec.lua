-- Checks the mapping of AI hunks to commits.
local G = require("ai_trail.git")
local T = require("ai_trail.transcript")

local wt = { "/r", "/r/.claude/worktrees/live", "/elsewhere/wt" }
check("repo path in main", G.repo_path(wt, "/r/src/a.c"), "src/a.c")
check("repo path in a listed worktree", G.repo_path(wt, "/r/.claude/worktrees/live/src/a.c"), "src/a.c")
check("repo path in a removed worktree", G.repo_path(wt, "/r/.claude/worktrees/gone/src/a.c"), "src/a.c")
check("repo path in an outside worktree", G.repo_path(wt, "/elsewhere/wt/src/a.c"), "src/a.c")
check("repo path outside the repo", G.repo_path(wt, "/other/src/a.c"), nil)
check("repo path of a sibling folder", G.repo_path(wt, "/rr/src/a.c"), nil)

local log = table.concat({
	"\30bbbb\31bb\31" .. (T.epoch("2026-03-01T13:00:00Z")) .. "\31second",
	"",
	"diff --git a/src/a.c b/src/a.c",
	"index 1..2 100644",
	"--- a/src/a.c",
	"+++ b/src/a.c",
	"@@ -3 +3 @@",
	"-int old_name = 0;",
	"+int new_name = 0;",
	"\30aaaa\31aa\31" .. (T.epoch("2026-03-01T12:30:00Z")) .. "\31first",
	"",
	"diff --git a/src/a.c b/src/a.c",
	"--- a/src/a.c",
	"+++ b/src/a.c",
	"@@ -0,0 +1,2 @@",
	"+int new_name = 0;",
	"+--- not a header",
	"diff --git a/gone.c b/gone.c",
	"--- a/gone.c",
	"+++ /dev/null",
	"@@ -1 +0,0 @@",
	"-int removed = 1;",
}, "\n")
local commits = G.parse_log(log)
check("two commits", #commits, 2)
check("commit fields", { commits[1].short, commits[1].subject }, { "bb", "second" })
check("added lines", commits[2].files["src/a.c"].add, { ["int new_name = 0;"] = true, ["--- not a header"] = true })
check("removed lines", commits[1].files["src/a.c"].del, { ["int old_name = 0;"] = true })
check("deleted file has no entry", commits[2].files["gone.c"], nil)

local function hunk(time, lines) return { file = "/r/src/a.c", time = time, lines = lines } end
local early = hunk("2026-03-01T12:00:00Z", { "+int new_name = 0;" })
local late = hunk("2026-03-01T12:45:00Z", { "+int new_name = 0;" })
local unrelated = hunk("2026-03-01T12:00:00Z", { "+int something_else;" })
local removal = hunk("2026-03-01T12:40:00Z", { "-int old_name = 0;" })
local map = G.match(commits, { early, late, unrelated, removal }, function(f) return G.repo_path(wt, f) end)
check("oldest commit after the edit wins", map[early] and map[early].short, "aa")
check("a commit before the edit does not count", map[late] and map[late].short, "bb")
check("unrelated lines do not match", map[unrelated], nil)
check("removed-only hunk matches on removed lines", map[removal] and map[removal].short, "bb")
check("commit lists its hunks", #commits[1].hunks, 2)
check(
	"overlap half",
	G.overlap(hunk(nil, { "+int new_name = 0;", "+int other_line;" }), commits[2].files["src/a.c"]),
	0.5
)

-- Plain git history, for repositories without AI edits.
local history = G.parse_hunks(
	table.concat({
		"\30cccc\31cc\31" .. T.epoch("2026-03-02T10:00:00Z") .. "\31add docs",
		"",
		"diff --git a/docs/new.md b/docs/new.md",
		"new file mode 100644",
		"--- /dev/null",
		"+++ b/docs/new.md",
		"@@ -0,0 +1,2 @@",
		"+# Title",
		"+text",
		"diff --git a/src/a.c b/src/a.c",
		"--- a/src/a.c",
		"+++ b/src/a.c",
		"@@ -4,3 +4,3 @@ int main(void)",
		" keep();",
		"-old();",
		"+--- not a header",
		" more();",
	}, "\n"),
	"/r"
)
check("one commit with two hunks", #history[1].hunks, 2)
local created, changed = history[1].hunks[1], history[1].hunks[2]
check("a new file is marked created", created.created, true)
check("hunk file is absolute", changed.file, "/r/src/a.c")
check("hunk ranges", { changed.old_start, changed.old_lines, changed.new_start, changed.new_lines }, { 4, 3, 4, 3 })
check("hunk lines keep header-like text", changed.lines, { " keep();", "-old();", "+--- not a header", " more();" })
check("hunk time is the commit time", changed.time, "2026-03-02T10:00:00Z")
local diff = G.parse_hunks("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b", "/r")
check("git diff output gives one commit without sha", { #diff, diff[1].sha, #diff[1].hunks }, { 1, nil, 1 })
check("a range without count is one line", diff[1].hunks[1].new_lines, 1)
