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
function M.matches(s, cwd)
	if s.project == M.encode(cwd) then
		return true
	end
	for _, c in ipairs(s.cwds or {}) do
		if c == cwd or c:sub(1, #cwd + 1) == cwd .. "/" then
			return true
		end
	end
	return false
end

-- Lists sessions, most recently written first.
--
-- opts.cwd keeps the sessions that belong to that folder.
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
		if not opts.cwd or M.matches(s, opts.cwd) then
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
	if d.isMeta or d.isSidechain or type(d.message) ~= "table" then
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

-- Adds the hunks of one Edit, MultiEdit or Write result to a prompt.
--
-- A Write that creates a file has no patch, so its content becomes one hunk.
local function add_hunks(prompt, r)
	if type(r) ~= "table" or type(r.filePath) ~= "string" then
		return
	end
	local patch = r.structuredPatch
	if type(patch) == "table" and #patch > 0 then
		for _, h in ipairs(patch) do
			if type(h.lines) == "table" then
				prompt.hunks[#prompt.hunks + 1] = {
					file = r.filePath,
					old_start = h.oldStart or 0,
					old_lines = h.oldLines or 0,
					new_start = h.newStart or 1,
					new_lines = h.newLines or 0,
					lines = h.lines,
				}
			end
		end
	elseif r.type == "create" and type(r.content) == "string" then
		local lines = vim.split(r.content, "\n", { plain = true })
		if lines[#lines] == "" then
			table.remove(lines)
		end
		for i, l in ipairs(lines) do
			lines[i] = "+" .. l
		end
		prompt.hunks[#prompt.hunks + 1] = {
			file = r.filePath,
			old_start = 0,
			old_lines = 0,
			new_start = 1,
			new_lines = #lines,
			lines = lines,
			created = true,
		}
	end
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
					current = { idx = #prompts + 1, text = text, time = d.timestamp, answer = {}, hunks = {} }
					prompts[#prompts + 1] = current
				elseif current then
					add_hunks(current, d.toolUseResult)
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

-- Converts a transcript timestamp, in UTC, to local "MM-DD HH:MM".
function M.local_time(iso)
	local y, mo, d, h, mi, s = (iso or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not y then
		return "           "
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

	local epoch = days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
	return os.date("%m-%d %H:%M", epoch)
end

return M
