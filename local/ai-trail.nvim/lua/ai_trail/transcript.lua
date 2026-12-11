-- Reads Claude Code session transcripts.
--
-- A transcript is a JSONL file in ~/.claude/projects/<encoded cwd>/.
-- Its format is not documented and changes between releases.
-- Every field read here is treated as optional.
local M = {}

local uv = vim.uv

function M.projects_dir()
	local base = vim.env.CLAUDE_CONFIG_DIR or vim.fs.joinpath(vim.env.HOME, ".claude")
	return vim.fs.joinpath(base, "projects")
end

-- Claude Code names a project folder after its cwd.
--
-- Every character that is not a letter or a digit becomes a dash.
function M.encode(path) return (path:gsub("[^%w]", "-")) end

local function decode(line)
	local ok, d = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
	if ok and type(d) == "table" then
		return d
	end
end

-- Reads the start and the end of a file, which hold a session's metadata.
local function read_ends(path, bytes)
	local f = io.open(path, "rb")
	if not f then
		return ""
	end
	local size = f:seek("end")
	local text
	f:seek("set", 0)
	if size <= 2 * bytes then
		text = f:read("*a")
	else
		local head = f:read(bytes)
		f:seek("set", size - bytes)
		text = head .. "\n" .. f:read(bytes)
	end
	f:close()
	return text or ""
end

-- Fills in a session's title, last prompt and working folders.
--
-- A session that moved into a worktree keeps its transcript in the
-- original project folder, with a relocated record naming the worktree.
function M.describe(s)
	local text = read_ends(s.file, 128 * 1024)
	local cwds = {}
	for cwd in text:gmatch('"cwd":"(.-)"') do
		cwds[cwd] = true
	end
	for cwd in text:gmatch('"relocatedCwd":"(.-)"') do
		cwds[cwd] = true
	end
	s.cwds = vim.tbl_keys(cwds)
	table.sort(s.cwds)

	local custom, ai, last
	for line in text:gmatch("[^\n]+") do
		if line:find('"type":"custom-title"', 1, true) then
			local d = decode(line)
			custom = d and d.customTitle or custom
		elseif line:find('"type":"ai-title"', 1, true) then
			local d = decode(line)
			ai = d and d.aiTitle or ai
		elseif line:find('"type":"last-prompt"', 1, true) then
			local d = decode(line)
			last = d and d.lastPrompt or last
		end
	end
	s.id = vim.fn.fnamemodify(s.file, ":t:r")
	s.project = vim.fn.fnamemodify(s.file, ":h:t")
	s.title = custom or ai or last or s.id
	s.last_prompt = last
	return s
end

-- A session belongs to a folder when it ran there or below it.
--
-- With ancestors set, a session that ran in a folder holding it belongs
-- too, since it may have edited files there.
function M.matches(s, cwd, ancestors)
	if s.project == M.encode(cwd) then
		return true
	end
	for _, c in ipairs(s.cwds or {}) do
		if c == cwd or c:sub(1, #cwd + 1) == cwd .. "/" then
			return true
		end
		if ancestors and cwd:sub(1, #c + 1) == c .. "/" then
			return true
		end
	end
	return false
end

-- Lists sessions, most recently written first.
--
-- opts.cwd keeps the sessions that belong to that folder, and
-- opts.ancestors those that ran in a folder holding it.
-- opts.scan bounds how many transcripts are opened.
function M.sessions(opts)
	opts = opts or {}
	local files = vim.fn.glob(vim.fs.joinpath(M.projects_dir(), "*", "*.jsonl"), true, true)
	local all = {}
	for _, file in ipairs(files) do
		local st = uv.fs_stat(file)
		if st then
			all[#all + 1] = { file = file, mtime = st.mtime.sec }
		end
	end
	table.sort(all, function(a, b) return a.mtime > b.mtime end)

	local out = {}
	for i, s in ipairs(all) do
		if i > (opts.scan or 300) or #out >= (opts.limit or math.huge) then
			break
		end
		M.describe(s)
		if not opts.cwd or M.matches(s, opts.cwd, opts.ancestors) then
			out[#out + 1] = s
		end
	end
	return out
end

local function text_of(content)
	if type(content) == "string" then
		return content
	end
	local parts = {}
	for _, block in ipairs(type(content) == "table" and content or {}) do
		if block.type == "text" and type(block.text) == "string" then
			parts[#parts + 1] = block.text
		end
	end
	if #parts > 0 then
		return table.concat(parts, "\n")
	end
end

-- Returns the text of a prompt the user typed, or nil for any other record.
--
-- Recent transcripts mark typed prompts with origin.kind "human".
-- Older ones have no origin: a plain string that is not a tag counts.
local function prompt_text(d)
	if d.isMeta or d.isSidechain or d.isCompactSummary or type(d.message) ~= "table" then
		return nil
	end
	local origin = d.origin
	if origin ~= nil then
		if type(origin) == "table" and origin.kind == "human" then
			return text_of(d.message.content)
		end
		return nil
	end
	local c = d.message.content
	if type(c) == "string" and not c:find("^%s*<") then
		return c
	end
end

local function split_lines(text)
	local lines = vim.split(text, "\n", { plain = true })
	if lines[#lines] == "" then
		table.remove(lines)
	end
	return lines
end

-- Adds one Edit, MultiEdit or Write result to a prompt.
--
-- The edit keeps the file as it was before, when the transcript has it,
-- so the file after the edit can be rebuilt. Each hunk points to its edit.
-- A Write that creates a file has no patch, so its content becomes one hunk.
local function add_edit(prompt, r, time)
	if type(r) ~= "table" or type(r.filePath) ~= "string" then
		return
	end
	local patch = r.structuredPatch
	local created = r.type == "create" and type(r.content) == "string"
	if not created and (type(patch) ~= "table" or #patch == 0) then
		return
	end
	local edit = {
		file = r.filePath,
		time = time,
		created = created,
		original = type(r.originalFile) == "string" and r.originalFile or nil,
		content = type(r.content) == "string" and r.content or nil,
		patch = patch,
		hunks = {},
	}
	if created then
		local lines = split_lines(r.content)
		for i, l in ipairs(lines) do
			lines[i] = "+" .. l
		end
		patch = { { oldStart = 0, oldLines = 0, newStart = 1, newLines = #lines, lines = lines } }
	end
	for _, h in ipairs(patch) do
		if type(h.lines) == "table" then
			local hunk = {
				file = r.filePath,
				time = time,
				prompt = prompt,
				edit = edit,
				created = created or nil,
				old_start = h.oldStart or 0,
				old_lines = h.oldLines or 0,
				new_start = h.newStart or 1,
				new_lines = h.newLines or 0,
				lines = h.lines,
			}
			edit.hunks[#edit.hunks + 1] = hunk
			prompt.hunks[#prompt.hunks + 1] = hunk
		end
	end
	prompt.edits[#prompt.edits + 1] = edit
end

-- Splits a transcript into prompts, each with its answer and its edits.
--
-- An edit belongs to the last prompt typed before it.
-- Edits made by subagents live in other files and are not read.
function M.parse(file)
	local prompts = {}
	local current
	for line in io.lines(file) do
		local user = line:find('"type":"user"', 1, true)
		if user or line:find('"type":"assistant"', 1, true) then
			local d = decode(line)
			if d and d.type == "user" then
				local text = prompt_text(d)
				if text then
					current = {
						idx = #prompts + 1,
						text = text,
						time = d.timestamp,
						answer = {},
						hunks = {},
						edits = {},
					}
					prompts[#prompts + 1] = current
				elseif current then
					add_edit(current, d.toolUseResult, d.timestamp or current.time)
				end
			elseif d and d.type == "assistant" and current and not d.isSidechain then
				local text = text_of(type(d.message) == "table" and d.message.content or nil)
				if text and text ~= "" then
					current.answer[#current.answer + 1] = text
				end
			end
		end
	end
	return prompts
end

local cache = {}

-- Parses a session, reusing the last result while the file is unchanged.
--
-- Each prompt gets a session field pointing back to s.
function M.load(s)
	local st = uv.fs_stat(s.file)
	local key = st and (st.mtime.sec .. ":" .. st.mtime.nsec .. ":" .. st.size) or ""
	local hit = cache[s.file]
	if not hit or hit.key ~= key then
		hit = { key = key, prompts = M.parse(s.file) }
		cache[s.file] = hit
	end
	for _, p in ipairs(hit.prompts) do
		p.session = s
	end
	return hit.prompts
end

-- Applies a structured patch to the lines of a file.
--
-- Hunks are in file order, and their old ranges count from 1.
function M.apply(lines, patch)
	local out, at = {}, 1
	for _, h in ipairs(patch or {}) do
		local first = math.max(h.oldStart or 1, 1)
		if (h.oldLines or 0) == 0 then
			first = (h.oldStart or 0) + 1
		end
		for i = at, first - 1 do
			out[#out + 1] = lines[i]
		end
		at = first
		for _, l in ipairs(h.lines or {}) do
			local c = l:sub(1, 1)
			if c == " " then
				out[#out + 1] = lines[at]
				at = at + 1
			elseif c == "-" then
				at = at + 1
			elseif c == "+" then
				out[#out + 1] = l:sub(2)
			end
		end
	end
	for i = at, #lines do
		out[#out + 1] = lines[i]
	end
	return out
end

-- Returns the lines of a file before an edit, or nil when not recorded.
function M.before(edit)
	if edit.created then
		return {}
	end
	return edit.original and split_lines(edit.original) or nil
end

-- Returns the lines of a file after an edit, or nil when not recorded.
function M.after(edit)
	if edit.content then
		return split_lines(edit.content)
	end
	local before = M.before(edit)
	return before and M.apply(before, edit.patch)
end

-- Returns the line number, after the edit, of the hunk's first change.
function M.first_change(h)
	local new = h.new_start
	for _, l in ipairs(h.lines) do
		local c = l:sub(1, 1)
		if c == "+" or c == "-" then
			return new
		elseif c == " " then
			new = new + 1
		end
	end
	return h.new_start
end

-- Returns the first added line worth searching for, and its line number.
--
-- Lines shorter than three characters, such as a lone brace, are skipped.
function M.anchor(h)
	local new = h.new_start
	for _, l in ipairs(h.lines) do
		local c = l:sub(1, 1)
		if c == "+" then
			local t = vim.trim(l:sub(2))
			if #t >= 3 then
				return t, new
			end
			new = new + 1
		elseif c == " " then
			new = new + 1
		end
	end
end

-- Finds where a hunk sits in the file as it is now.
--
-- Later edits move lines, so the recorded number can be stale. The anchor
-- line is searched for, and the match closest to the recorded line wins.
-- Returns the line and whether the anchor was found.
function M.locate(lines, h)
	local anchor, recorded = M.anchor(h)
	recorded = recorded or M.first_change(h)
	local last = math.max(lines and #lines or 1, 1)
	if not lines then
		return recorded, false
	end
	if not anchor then
		return math.min(recorded, last), true
	end
	local best
	for i, l in ipairs(lines) do
		if vim.trim(l) == anchor and (not best or math.abs(i - recorded) < math.abs(best - recorded)) then
			best = i
		end
	end
	if best then
		return best, true
	end
	return math.min(recorded, last), false
end

-- Places a hunk in the file as it is now, for highlighting.
--
-- The anchor line fixes where the hunk's new side starts. An added line
-- is marked only while its text still matches the file. Removed lines go
-- above the line that now follows them.
--
-- Returns { start, added = rows, removed = { { row, lines } } }, or nil
-- when the hunk is no longer in the file.
function M.place(lines, h)
	if not lines then
		return nil
	end
	local anchor, anchor_new = M.anchor(h)
	local base, matched = h.new_start, anchor ~= nil
	if anchor then
		local row, found = M.locate(lines, h)
		if not found then
			return nil
		end
		base = row - (anchor_new - h.new_start)
	end

	local added, removed, pending, row = {}, {}, {}, base
	local function flush()
		if #pending > 0 then
			removed[#removed + 1] = { row = row, lines = pending }
			pending = {}
		end
	end
	for _, l in ipairs(h.lines) do
		local c, text = l:sub(1, 1), vim.trim(l:sub(2))
		if c == "-" then
			pending[#pending + 1] = l:sub(2)
		elseif c == "+" or c == " " then
			flush()
			local same = lines[row] ~= nil and vim.trim(lines[row]) == text
			if c == "+" and same then
				added[#added + 1] = row
			elseif same and #text >= 3 then
				matched = true
			end
			row = row + 1
		end
	end
	flush()
	if not matched or (#added == 0 and #removed == 0) then
		return nil
	end
	local start = added[1] or removed[1].row
	return { start = math.min(start, math.max(#lines, 1)), added = added, removed = removed }
end

-- Builds a unified diff of one hunk, for the snacks diff previewer.
function M.hunk_diff(h, name)
	local out = {
		"diff --git a/" .. name .. " b/" .. name,
		h.created and "--- /dev/null" or "--- a/" .. name,
		"+++ b/" .. name,
		("@@ -%d,%d +%d,%d @@"):format(h.old_start, h.old_lines, h.new_start, h.new_lines),
	}
	return table.concat(vim.list_extend(out, h.lines), "\n")
end

-- Counts the lines a hunk adds and removes.
function M.stat(h)
	local add, del = 0, 0
	for _, l in ipairs(h.lines) do
		local c = l:sub(1, 1)
		if c == "+" then
			add = add + 1
		elseif c == "-" then
			del = del + 1
		end
	end
	return add, del
end

-- Returns one line that names a prompt in a list.
--
-- A slash command shows as its name and arguments.
-- Pasted blocks show as [pasted].
function M.summary(text)
	local name = text:match("<command%-name>(.-)</command%-name>")
	if name then
		local args = text:match("<command%-args>(.-)</command%-args>") or ""
		text = name .. " " .. args
	end
	text = text:gsub("<pasted_content.-</pasted_content>", "[pasted]")
	return vim.trim(text:gsub("%s+", " "))
end

-- Converts a transcript timestamp, in UTC, to seconds since 1970.
function M.epoch(iso)
	local y, mo, d, h, mi, s = (iso or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not y then
		return nil
	end
	y, mo, d = tonumber(y), tonumber(mo), tonumber(d)

	-- Days since 1970-01-01, from Howard Hinnant's days_from_civil.
	if mo <= 2 then
		y = y - 1
	end
	local era = math.floor(y / 400)
	local yoe = y - era * 400
	local doy = math.floor((153 * (mo + (mo > 2 and -3 or 9)) + 2) / 5) + d - 1
	local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
	local days = era * 146097 + doe - 719468

	return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end

-- Converts a transcript timestamp, in UTC, to local "MM-DD HH:MM".
function M.local_time(iso)
	local epoch = M.epoch(iso)
	return epoch and os.date("%m-%d %H:%M", epoch) or "           "
end

return M
