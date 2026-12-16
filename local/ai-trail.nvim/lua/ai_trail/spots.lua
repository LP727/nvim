-- Opens a trail: code spots that Claude points at, shown in the review tab.
--
-- A trail is a JSON file. Each spot names a file, a line range, the text
-- of its first line and a note. The review marks the range and shows the
-- note above it.
local M = {}

M.EXAMPLE = [[{"title": "Boot sequence", "root": "/path/to/repo", "session": "<session id>",
 "spots": [{"file": "src/boot.c", "start": 40, "end": 58,
            "text": "void boot(void)", "note": "Waits for the clock"}]}]]

-- Reads and checks a trail file. Returns the trail, or nil and an error.
function M.read(path)
	local ok, lines = pcall(vim.fn.readfile, path)
	if not ok then
		return nil, ("trail: cannot read %s"):format(path)
	end
	local okj, trail = pcall(vim.json.decode, table.concat(lines, "\n"), { luanil = { object = true, array = true } })
	if not okj or type(trail) ~= "table" then
		return nil, ("trail: %s is not JSON"):format(path)
	end
	if type(trail.root) ~= "string" or type(trail.spots) ~= "table" or #trail.spots == 0 then
		return nil, "trail: needs root and at least one spot"
	end
	for i, s in ipairs(trail.spots) do
		if type(s.file) ~= "string" or type(s.start) ~= "number" then
			return nil, ("trail: spot %d needs file and start"):format(i)
		end
	end
	return trail
end

-- Turns a spot into a hunk the review can mark, or nil when the file is
-- missing.
--
-- The lines come from the file as it is now. When the spot's text has
-- moved, the range moves with the line closest to the given start.
function M.hunk(spot, root, lines)
	if not lines then
		return nil
	end
	local start = math.max(spot.start, 1)
	local finish = math.max(spot["end"] or start, start)
	if type(spot.text) == "string" and vim.trim(spot.text) ~= "" then
		local want, best = vim.trim(spot.text), nil
		for i, l in ipairs(lines) do
			if vim.trim(l) == want and (not best or math.abs(i - start) < math.abs(best - start)) then
				best = i
			end
		end
		if best then
			finish, start = finish + best - start, best
		end
	end
	finish = math.min(finish, #lines)
	start = math.min(start, finish)
	local body = {}
	for i = start, finish do
		body[#body + 1] = "+" .. lines[i]
	end
	local file = spot.file:sub(1, 1) == "/" and spot.file or (root .. "/" .. spot.file)
	return {
		file = file,
		path = file:sub(1, #root + 1) == root .. "/" and file:sub(#root + 2) or file,
		old_start = start - 1,
		old_lines = 0,
		new_start = start,
		new_lines = #body,
		lines = body,
		note = spot.note,
		spot = true,
	}
end

-- Opens the review tab on a trail file.
function M.open(path)
	local trail, err = M.read(path)
	if not trail then
		Snacks.notify.error(err .. "\n" .. M.EXAMPLE)
		return
	end
	local root = trail.root:gsub("/$", "")
	local session = trail.session and { session = { id = trail.session } } or nil
	require("ai_trail.link").remember(trail.session)
	local hunks, missing = {}, {}
	for _, spot in ipairs(trail.spots) do
		local file = spot.file:sub(1, 1) == "/" and spot.file or (root .. "/" .. spot.file)
		local lines = vim.fn.filereadable(file) == 1 and vim.fn.readfile(file) or nil
		local h = M.hunk(spot, root, lines)
		if h then
			h.prompt = session
			hunks[#hunks + 1] = h
		else
			missing[#missing + 1] = spot.file
		end
	end
	if #missing > 0 then
		Snacks.notify.warn("Trail files not found: " .. table.concat(missing, ", "))
	end
	-- Files follow the trail's order, so ]f walks a sequence as written.
	local order, seen = {}, {}
	for _, h in ipairs(hunks) do
		if not seen[h.file] then
			seen[h.file] = true
			order[#order + 1] = h.file
		end
	end
	local model = { root = root, owner = {}, hunks = hunks, order = order }
	require("ai_trail.review").review(model, hunks, trail.title or "Trail")
end

return M
