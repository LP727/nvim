-- Checks the selection model.
local Model = require("ai_trail.model")

local p1 = { idx = 1, time = "2026-03-01T12:00:00Z" }
local p2 = { idx = 2, time = "2026-03-01T13:00:00Z" }
local p3 = { idx = 3, time = "2026-03-01T14:00:00Z" }
local a = { prompt = p1, file = "/r/a" }
local b = { prompt = p2, file = "/r/b" }
local c = { prompt = p2, file = "/r/c" }
local stale = { prompt = p3, file = "/r/d" }
local live = { prompt = p3, file = "/r/e" }
local c1 = { short = "c1", hunks = { a, b } }
local c2 = { short = "c2", hunks = { c } }
local empty = { short = "c3", hunks = {} }
local map = { [a] = c1, [b] = c1, [c] = c2 }
local m = Model.build({ c2, c1, empty }, map, { a, b, c, stale, live }, function(h) return h == live end)

check(
	"commits with hunks, not committed first",
	vim.tbl_map(function(x) return x.short end, m.commits),
	{ "working", "c2", "c1" }
)
check("prompts newest first", vim.tbl_map(function(p) return p.idx end, m.prompts), { 3, 2, 1 })
check("a rewritten hunk belongs to nothing", m.owner[stale], nil)
check("prompts of a commit", vim.tbl_map(function(p) return p.idx end, Model.prompts_of(m, { c1 })), { 2, 1 })
check("commits of a prompt", vim.tbl_map(function(x) return x.short end, Model.commits_of(m, { p2 })), { "c2", "c1" })
check("hunks of a commit and a prompt", Model.hunks(m, { c1 }, { p2 }), { b })
check("hunks of a commit, all prompts", Model.hunks(m, { c1 }, nil), { a, b })
check("hunks of a prompt, all commits", Model.hunks(m, nil, { p3 }), { live })
check("count", Model.count(m, p2, { c1, c2 }), 2)

-- Plain git history.
local w1, h1, h2 = { file = "/r/w" }, { file = "/r/x" }, { file = "/r/y" }
local g1 = { short = "g1", hunks = { h1, h2 } }
local g2 = { short = "g2", hunks = {} }
local gm = Model.build_git({ g1, g2 }, { w1 })
check(
	"git model lists working first, skips empty commits",
	vim.tbl_map(function(x) return x.short end, gm.commits),
	{ "working", "g1" }
)
check("git model has no prompts", gm.prompts, {})
check("git model hunks of a commit", Model.hunks(gm, { g1 }, nil), { h1, h2 })
check("git model without changes lists only commits", #Model.build_git({ g1 }, {}).commits, 1)
check("git model commit has no prompts", Model.prompts_of(gm, { g1 }), {})
check("git model hunks of no prompt", Model.commits_of(gm, {}), {})
