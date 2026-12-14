-- Highlights AI hunks in the buffers of the files they changed.
--
-- The hunks shown are the scope: the prompt, commit or session picked last.
local T = require("ai_trail.transcript")

local M = {}

local ns = vim.api.nvim_create_namespace("ai_trail")

-- { label = string, hunks = hunk[] }, or nil before anything is picked.
M.scope = nil
M.enabled = false

-- Shows the lines a hunk removed, as virtual lines above where they were.
M.overlay = false

local function define_highlights()
	vim.api.nvim_set_hl(0, "AiTrailAdd", { link = "Added", default = true })
	vim.api.nvim_set_hl(0, "AiTrailAddLine", { link = "DiffAdd", default = true })
	vim.api.nvim_set_hl(0, "AiTrailDelete", { link = "Removed", default = true })
	vim.api.nvim_set_hl(0, "AiTrailDeleteLine", { link = "DiffDelete", default = true })
	vim.api.nvim_set_hl(0, "AiTrailSpot", { fg = "#957FB8", default = true })
	vim.api.nvim_set_hl(0, "AiTrailSpotLine", { link = "DiffChange", default = true })
	vim.api.nvim_set_hl(0, "AiTrailNote", { fg = "#957FB8", italic = true, default = true })
end

local function hunks_of(path)
	local out = {}
	for _, h in ipairs(M.scope and M.scope.hunks or {}) do
		if h.file == path then
			out[#out + 1] = h
		end
	end
	return out
end

-- Hunks placed in each buffer: { start, finish, hunk }, by start line.
M.placed = {}

-- Runs of marked lines in each buffer: { start, finish }, by start line.
M.blocks = {}

-- Groups marked lines into runs of adjacent lines.
--
-- One AI edit can leave several runs, where later edits changed the lines
-- between them. Each run is a stop for hunk navigation.
function M.group(rows)
	local sorted = vim.list_slice(rows)
	table.sort(sorted)
	local blocks = {}
	for _, r in ipairs(sorted) do
		local last = blocks[#blocks]
		if last and r <= last.finish + 1 then
			last.finish = math.max(last.finish, r)
		else
			blocks[#blocks + 1] = { start = r, finish = r }
		end
	end
	return blocks
end

-- Returns the run of marked lines that holds a line, or nil.
function M.block_at(buf, row)
	for _, b in ipairs(M.blocks[buf] or {}) do
		if b.start <= row and row <= b.finish then
			return b
		end
	end
end

-- Redraws the marks of one buffer and records where its hunks sit.
function M.refresh(buf)
	if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
		return
	end
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	vim.b[buf].ai_trail_starts = nil
	M.placed[buf] = nil
	M.blocks[buf] = nil
	-- A file shown from git history names the file it stands for.
	local file = vim.b[buf].ai_trail_file
	if not M.enabled or (vim.bo[buf].buftype ~= "" and not file) then
		return
	end
	local hunks = hunks_of(file or vim.api.nvim_buf_get_name(buf))
	if #hunks == 0 then
		return
	end

	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	local tab = string.rep(" ", vim.bo[buf].tabstop)
	local placed, rows = {}, {}
	for _, h in ipairs(hunks) do
		local place = T.place(lines, h)
		if place then
			local finish = place.start
			for _, row in ipairs(place.added) do
				finish = math.max(finish, row)
			end
			for _, r in ipairs(place.removed) do
				finish = math.max(finish, math.min(r.row, #lines))
			end
			placed[#placed + 1] = { start = place.start, finish = finish, hunk = h }
			vim.list_extend(rows, place.added)
			for _, r in ipairs(place.removed) do
				rows[#rows + 1] = math.min(r.row, #lines)
			end
			-- A trail spot is not a change: it gets its own color and its note.
			for _, row in ipairs(place.added) do
				vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
					sign_text = "▍",
					sign_hl_group = h.spot and "AiTrailSpot" or "AiTrailAdd",
					line_hl_group = h.spot and "AiTrailSpotLine" or "AiTrailAddLine",
					priority = 20,
				})
			end
			if h.note and h.note ~= "" then
				vim.api.nvim_buf_set_extmark(buf, ns, place.start - 1, 0, {
					virt_lines = { { { "▶ " .. h.note, "AiTrailNote" } } },
					virt_lines_above = true,
				})
			end
			for _, r in ipairs(place.removed) do
				-- Lines removed at the end of the file go below the last line.
				local below = r.row > #lines
				local opts = { sign_text = "▁", sign_hl_group = "AiTrailDelete", priority = 20 }
				if M.overlay then
					opts.virt_lines = vim.tbl_map(
						function(text) return { { (text:gsub("\t", tab)), "AiTrailDeleteLine" } } end,
						r.lines
					)
					opts.virt_lines_above = not below
				end
				vim.api.nvim_buf_set_extmark(buf, ns, math.min(r.row, #lines) - 1, 0, opts)
			end
		end
	end
	table.sort(placed, function(a, b) return a.start < b.start end)
	M.placed[buf] = placed
	M.blocks[buf] = M.group(rows)
	vim.b[buf].ai_trail_starts = vim.tbl_map(function(b) return b.start end, M.blocks[buf])
end

-- Returns the placed hunk that covers a line of a buffer, or nil.
function M.hunk_at(buf, row)
	for _, p in ipairs(M.placed[buf] or {}) do
		if p.start <= row and row <= p.finish then
			return p
		end
	end
end

function M.refresh_all()
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		M.refresh(buf)
	end
end

-- Shows the hunks of a new scope.
function M.set_scope(label, hunks)
	M.scope = { label = label, hunks = hunks }
	M.enabled = true
	M.refresh_all()
end

function M.toggle()
	M.enabled = not M.enabled
	M.refresh_all()
	local what = M.scope and M.scope.label or "nothing"
	Snacks.notify.info(M.enabled and ("AI marks on: " .. what) or "AI marks off")
end

function M.toggle_overlay()
	M.overlay = not M.overlay
	M.enabled = M.enabled or M.overlay
	M.refresh_all()
end

-- Moves the cursor to the next or previous run of marked lines.
--
-- Past the last run, the search wraps to the first one, unless wrap is
-- false. Returns false when there was no run to move to.
function M.jump(forward, wrap)
	local starts = vim.b.ai_trail_starts
	if not M.enabled or not starts or #starts == 0 then
		if wrap ~= false then
			Snacks.notify.info("No AI hunks marked in this buffer")
		end
		return false
	end
	local row = vim.api.nvim_win_get_cursor(0)[1]
	for _ = 1, vim.v.count1 do
		local target
		if forward then
			for _, s in ipairs(starts) do
				if s > row then
					target = s
					break
				end
			end
			target = target or (wrap ~= false and starts[1] or nil)
		else
			for i = #starts, 1, -1 do
				if starts[i] < row then
					target = starts[i]
					break
				end
			end
			target = target or (wrap ~= false and starts[#starts] or nil)
		end
		if not target then
			break
		end
		row = target
	end
	if row == vim.api.nvim_win_get_cursor(0)[1] then
		return false
	end
	vim.cmd("normal! m'")
	vim.api.nvim_win_set_cursor(0, { row, 0 })
	return true
end

function M.setup()
	define_highlights()
	local group = vim.api.nvim_create_augroup("ai_trail_marks", { clear = true })
	vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = define_highlights })
	vim.api.nvim_create_autocmd("BufWinEnter", {
		group = group,
		callback = function(ev) M.refresh(ev.buf) end,
	})

	-- Edits move lines, so marks are placed again once typing pauses.
	local pending = {}
	vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
		group = group,
		callback = function(ev)
			if not M.enabled or pending[ev.buf] then
				return
			end
			pending[ev.buf] = true
			vim.defer_fn(function()
				pending[ev.buf] = nil
				M.refresh(ev.buf)
			end, 300)
		end,
	})
end

return M
