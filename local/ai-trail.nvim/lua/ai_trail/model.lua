-- Holds the commits and prompts of a repository, and the hunks that a
-- selection of either leads to.
local T = require("ai_trail.transcript")
local G = require("ai_trail.git")

local M = {}

local function newer(a, b)
	local ta, tb = T.epoch(a.time) or 0, T.epoch(b.time) or 0
	if ta ~= tb then
		return ta > tb
	end
	return a.idx > b.idx
end

local function set(list)
	local s = {}
	for _, x in ipairs(list or {}) do
		s[x] = true
	end
	return s
end

-- Builds the model from commits already matched to hunks.
--
-- A hunk belongs to the commit that holds it. A hunk in no commit belongs
-- to the "not committed" entry when it is still in its file, which
-- placeable tells. Other hunks were rewritten later and belong to nothing.
function M.build(commits, map, hunks, placeable)
	local uncommitted = { short = "working", subject = "not committed", uncommitted = true, hunks = {} }
	local owner = {}
	for _, h in ipairs(hunks) do
		if map[h] then
			owner[h] = map[h]
		elseif placeable(h) then
			owner[h] = uncommitted
			uncommitted.hunks[#uncommitted.hunks + 1] = h
		end
	end

	local list = {}
	if #uncommitted.hunks > 0 then
		list[1] = uncommitted
	end
	for _, c in ipairs(commits) do
		if #(c.hunks or {}) > 0 then
			list[#list + 1] = c
		end
	end

	local prompts, owned = {}, {}
	for _, h in ipairs(hunks) do
		if owner[h] then
			if not owned[h.prompt] then
				owned[h.prompt] = {}
				prompts[#prompts + 1] = h.prompt
			end
			table.insert(owned[h.prompt], h)
		end
	end
	table.sort(prompts, newer)

	return { commits = list, prompts = prompts, owner = owner, hunks_of = owned, hunks = hunks }
end

-- Returns the hunks of the selected commits and prompts, in the order made.
--
-- A nil selection on one side takes every item of that side.
function M.hunks(model, commits, prompts)
	local cs, ps = set(commits), set(prompts)
	local out = {}
	for _, h in ipairs(model.hunks) do
		local c = model.owner[h]
		if c and (not commits or cs[c]) and (not prompts or ps[h.prompt]) then
			out[#out + 1] = h
		end
	end
	return out
end

-- Returns the prompts with hunks in the selected commits, newest first.
function M.prompts_of(model, commits)
	local cs, seen = set(commits), {}
	for _, h in ipairs(model.hunks) do
		if h.prompt and cs[model.owner[h]] then
			seen[h.prompt] = true
		end
	end
	return vim.tbl_filter(function(p) return seen[p] end, model.prompts)
end

-- Returns the commits that hold hunks of the selected prompts, in the
-- order of the commits list.
function M.commits_of(model, prompts)
	local ps, seen = set(prompts), {}
	for _, h in ipairs(model.hunks) do
		if ps[h.prompt] and model.owner[h] then
			seen[model.owner[h]] = true
		end
	end
	return vim.tbl_filter(function(c) return seen[c] end, model.commits)
end

-- Counts the hunks of a prompt that the selected commits hold.
function M.count(model, prompt, commits) return #M.hunks(model, commits, { prompt }) end

-- Builds the model of plain git history, for a repository without AI edits.
--
-- Every commit with changes is listed, after "working" for the changes
-- not committed yet. There are no prompts.
function M.build_git(commits, working)
	local list, owner, hunks = {}, {}, {}
	local function add(c)
		if #c.hunks == 0 then
			return
		end
		list[#list + 1] = c
		for _, h in ipairs(c.hunks) do
			owner[h] = c
			hunks[#hunks + 1] = h
		end
	end
	add({ short = "working", subject = "not committed", uncommitted = true, hunks = working })
	for _, c in ipairs(commits) do
		add(c)
	end
	return { commits = list, prompts = {}, owner = owner, hunks_of = {}, hunks = hunks, git_only = true }
end

-- Loads the model of the repository that holds dir, or nil outside one.
--
-- Hunks come from the newest sessions that ran in the repository, below
-- it, or in a folder that holds it. Hunks of other files are dropped.
--
-- With no AI edits found, the model holds the plain git history instead.
function M.load(dir, opts)
	local root = G.toplevel(dir)
	if not root then
		return nil
	end
	local worktrees = G.worktrees(root)
	if #worktrees == 0 then
		worktrees = { root }
	end
	local function path_of(file) return G.repo_path(worktrees, file) end

	local hunks = {}
	local sessions = T.sessions({ cwd = root, ancestors = true, scan = opts.scan, limit = opts.sessions })
	for _, s in ipairs(sessions) do
		for _, p in ipairs(T.load(s)) do
			for _, h in ipairs(p.hunks) do
				-- The copy points at this checkout's file, whatever worktree
				-- the edit was made in.
				local path = path_of(h.file)
				if path then
					local copy = {}
					for k, v in pairs(h) do
						copy[k] = v
					end
					copy.file, copy.path = root .. "/" .. path, path
					hunks[#hunks + 1] = copy
				end
			end
		end
	end

	G.depth = opts.depth
	local commits = G.log(root)
	local map = G.match(commits, hunks, function(file) return file:sub(#root + 2) end)

	local cache = {}
	local function placeable(h)
		if cache[h.file] == nil then
			cache[h.file] = vim.fn.filereadable(h.file) == 1 and vim.fn.readfile(h.file) or false
		end
		return T.place(cache[h.file] or nil, h) ~= nil
	end
	local model = M.build(commits, map, hunks, placeable)
	if #model.prompts == 0 then
		model = M.build_git(G.history(root), G.working(root))
	end
	model.root = root
	return model
end

return M
