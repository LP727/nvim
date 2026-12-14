-- Lays out key help as keycaps: each key on a yellow cap, its description
-- in plain text, in aligned columns.
local M = {}

M.CAP = "AiTrailKeyCap"
M.INTRO = "AiTrailKeyIntro"

function M.define_colors()
	vim.api.nvim_set_hl(0, M.CAP, { fg = "#1F1F28", bg = "#E6C384", bold = true, default = true })
	vim.api.nvim_set_hl(0, M.INTRO, { link = "Comment", default = true })
end

local GAP = "   "

-- Lays out { key, description } pairs in a grid.
--
-- Every cap is as wide as the widest key, and every cell as wide as the
-- widest cell, so the columns line up. As many columns as fit in width
-- are used, or one when width is nil. An intro line goes first when given.
--
-- Returns the lines and the highlights as { line, first byte, last byte,
-- group }.
function M.render(pairs, width, intro)
	local key_w, desc_w = 0, 0
	for _, p in ipairs(pairs) do
		key_w = math.max(key_w, vim.fn.strdisplaywidth(p[1]))
		desc_w = math.max(desc_w, vim.fn.strdisplaywidth(p[2]))
	end
	local cell_w = 1 + key_w + 2 + 1 + desc_w
	local columns = 1
	if width then
		columns = math.max(math.floor((width - 1 + #GAP) / (cell_w + #GAP)), 1)
	end

	local lines, hls = {}, {}
	if intro then
		lines[1] = " " .. intro
		hls[1] = { 1, 1, #lines[1], M.INTRO }
	end
	local line
	for i, p in ipairs(pairs) do
		if (i - 1) % columns == 0 then
			if line then
				lines[#lines + 1] = (line:gsub("%s+$", ""))
			end
			line = " "
		else
			line = line .. GAP
		end
		local cap = " " .. p[1] .. string.rep(" ", key_w - vim.fn.strdisplaywidth(p[1])) .. " "
		hls[#hls + 1] = { #lines + 1, #line, #line + #cap, M.CAP }
		line = line .. cap .. " " .. p[2] .. string.rep(" ", desc_w - vim.fn.strdisplaywidth(p[2]))
	end
	if line then
		lines[#lines + 1] = (line:gsub("%s+$", ""))
	end
	return lines, hls
end

-- Writes the help into a buffer and colors it. Returns its line count.
function M.fill(buf, pairs, width, intro)
	local ns = vim.api.nvim_create_namespace("ai_trail_keys")
	local lines, hls = M.render(pairs, width, intro)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	for _, h in ipairs(hls) do
		vim.api.nvim_buf_set_extmark(buf, ns, h[1] - 1, h[2], { end_col = h[3], hl_group = h[4] })
	end
	return #lines
end

return M
