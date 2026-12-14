-- Maps AI hunks to the commits that contain them.
--
-- A commit contains a hunk when it changes the same file, was committed
-- after the edit, and adds at least half of the hunk's added lines.
local T = require("ai_trail.transcript")

local M = {}

-- Commits read per repository.
M.depth = 100

-- Lines shorter than this match too many places to count.
local MIN_LINE = 3

-- Seconds of slack between the edit time and the commit time.
local SKEW = 60

local function os_date(epoch) return os.date("!%Y-%m-%dT%H:%M:%SZ", epoch) end

local function git(args)
	local out = vim.system(vim.list_extend({ "git" }, args), { text = true }):wait()
	if out.code ~= 0 then
		return nil
	end
	return out.stdout
end

function M.toplevel(dir)
	local out = git({ "-C", dir, "rev-parse", "--show-toplevel" })
	return out and vim.trim(out) or nil
end

-- Lists the paths of a repository's worktrees, the main one included.
function M.worktrees(root)
	local out = git({ "-C", root, "worktree", "list", "--porcelain" }) or ""
	local list = {}
	for path in out:gmatch("worktree ([^\n]+)") do
		list[#list + 1] = path
	end
	return list
end

-- Returns the path of a file relative to its repository, or nil.
--
-- worktrees starts with the main checkout, as git lists them. Claude Code
-- worktrees sit in .claude/worktrees/<name>/ under the main checkout. One
-- that was removed is no longer listed, so that folder is stripped by name.
function M.repo_path(worktrees, file)
	local main = worktrees[1]
	local dirs = vim.deepcopy(worktrees)
	table.sort(dirs, function(x, y) return #x > #y end)
	for _, dir in ipairs(dirs) do
		if file:sub(1, #dir + 1) == dir .. "/" then
			local path = file:sub(#dir + 2)
			if dir == main then
				path = path:match("^%.claude/worktrees/[^/]+/(.+)$") or path
			end
			return path
		end
	end
end

-- Splits `git log -p -U0` output into commits and their changed lines.
--
-- Each commit header line starts with the record separator, 0x1e, and
-- holds the full sha, short sha, commit time and subject split by 0x1f.
function M.parse_log(text)
	local commits, c, file = {}, nil, nil
	for line in vim.gsplit(text, "\n", { plain = true }) do
		if line:sub(1, 1) == "\30" then
			local sha, short, time, subject = line:sub(2):match("^(%x+)\31(%x+)\31(%d+)\31(.*)$")
			c = { sha = sha, short = short, time = tonumber(time), subject = subject, files = {} }
			commits[#commits + 1] = c
			file = nil
		elseif c then
			if line:find("^diff %-%-git ") then
				file = nil
			elseif not file and line:find("^%+%+%+ b/") then
				file = { add = {}, del = {} }
				c.files[line:sub(7)] = file
			elseif file and not line:find("^@@") then
				local ch, t = line:sub(1, 1), vim.trim(line:sub(2))
				if #t >= MIN_LINE then
					if ch == "+" then
						file.add[t] = true
					elseif ch == "-" then
						file.del[t] = true
					end
				end
			end
		end
	end
	return commits
end

local log_cache = {}

-- Reads the newest commits of HEAD, cached until HEAD moves.
function M.log(root)
	local head = git({ "-C", root, "rev-parse", "HEAD" })
	if not head then
		return {}
	end
	local hit = log_cache[root]
	if hit and hit.head == head then
		return hit.commits
	end
	local out = git({
		"-C",
		root,
		"log",
		"-n",
		tostring(M.depth),
		"-p",
		"-U0",
		"--no-color",
		"--no-ext-diff",
		"--format=%x1e%H%x1f%h%x1f%ct%x1f%s",
	}) or ""
	local commits = M.parse_log(out)
	log_cache[root] = { head = head, commits = commits }
	return commits
end

-- Returns the share of a hunk's lines that a commit file changes too.
--
-- Added lines are compared when the hunk has some. A hunk that only
-- removes lines is compared on those instead.
function M.overlap(h, f)
	local plus, minus, hit_plus, hit_minus = 0, 0, 0, 0
	for _, l in ipairs(h.lines) do
		local ch, t = l:sub(1, 1), vim.trim(l:sub(2))
		if #t >= MIN_LINE then
			if ch == "+" then
				plus = plus + 1
				hit_plus = hit_plus + (f.add[t] and 1 or 0)
			elseif ch == "-" then
				minus = minus + 1
				hit_minus = hit_minus + (f.del[t] and 1 or 0)
			end
		end
	end
	if plus > 0 then
		return hit_plus / plus
	end
	return minus > 0 and hit_minus / minus or 0
end

-- Assigns each hunk to the oldest commit that contains it.
--
-- commits are newest first, as git log gives them. Each commit gets a
-- hunks list. Returns a table from hunk to commit.
function M.match(commits, hunks, path_of)
	for _, c in ipairs(commits) do
		c.hunks = {}
	end
	local map = {}
	for _, h in ipairs(hunks) do
		local path = path_of(h.file)
		local t = T.epoch(h.time) or 0
		for i = #commits, 1, -1 do
			local c = commits[i]
			local f = path and c.files[path]
			if f and c.time + SKEW >= t and M.overlap(h, f) >= 0.5 then
				map[h] = c
				c.hunks[#c.hunks + 1] = h
				break
			end
		end
	end
	return map
end

-- Maps hunks to the commits of the repository that holds dir.
--
-- Returns the map from hunk to commit and the commits, or nil outside a
-- repository.
function M.map(dir, hunks)
	local root = M.toplevel(dir)
	if not root then
		return nil
	end
	local worktrees = M.worktrees(root)
	if #worktrees == 0 then
		worktrees = { root }
	end
	local commits = M.log(root)
	local map = M.match(commits, hunks, function(file) return M.repo_path(worktrees, file) end)
	return map, commits, root
end

-- Splits `git log -p` or `git diff` output into commits and their hunks.
--
-- Hunks take the shape of transcript hunks, so the review shows them the
-- same way. Output without commit headers, such as `git diff`, gives one
-- commit with no sha.
function M.parse_hunks(text, root)
	local commits, c, file, path, created, h = {}, nil, nil, nil, false, nil
	for line in vim.gsplit(text, "\n", { plain = true }) do
		if line:sub(1, 1) == "\30" then
			local sha, short, time, subject = line:sub(2):match("^(%x+)\31(%x+)\31(%d+)\31(.*)$")
			c = { sha = sha, short = short, time = tonumber(time), subject = subject, hunks = {} }
			commits[#commits + 1] = c
			file, h = nil, nil
		elseif line:find("^diff %-%-git ") then
			file, h, created = nil, nil, false
			if not c then
				c = { hunks = {} }
				commits[#commits + 1] = c
			end
		elseif not h and line:find("^%-%-%- /dev/null") then
			created = true
		elseif not h and line:find("^%+%+%+ b/") then
			path = line:sub(7)
			file = root .. "/" .. path
		elseif file and line:find("^@@ ") then
			local old_s, ol, ns, nl = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@")
			h = {
				file = file,
				path = path,
				old_start = tonumber(old_s),
				old_lines = ol == "" and 1 or tonumber(ol),
				new_start = tonumber(ns),
				new_lines = nl == "" and 1 or tonumber(nl),
				lines = {},
				created = created or nil,
				time = c.time and os_date(c.time) or nil,
			}
			c.hunks[#c.hunks + 1] = h
		elseif h and line:find("^[ +-]") then
			h.lines[#h.lines + 1] = line
		end
	end
	return commits
end

local function run(root, args) return git(vim.list_extend({ "-C", root }, args)) or "" end

-- Reads the newest commits of HEAD with their hunks.
function M.history(root)
	local out = run(root, {
		"log",
		"-n",
		tostring(M.depth),
		"-p",
		"--no-color",
		"--no-ext-diff",
		"--format=%x1e%H%x1f%h%x1f%ct%x1f%s",
	})
	return M.parse_hunks(out, root)
end

-- Returns the hunks of the changes not committed yet.
function M.working(root)
	local commits = M.parse_hunks(run(root, { "diff", "--no-color", "--no-ext-diff", "HEAD" }), root)
	return commits[1] and commits[1].hunks or {}
end

return M
