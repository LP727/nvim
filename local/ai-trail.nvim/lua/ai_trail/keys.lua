-- Lays out key help: each key in yellow, its description in plain text.
local M = {}

M.HL = "AiTrailKey"

function M.define_colors() vim.api.nvim_set_hl(0, M.HL, { fg = "#E6C384", bold = true, default = true }) end

local SEP = "   "

-- Lays out { key, description } pairs as lines of " key: description".
--
-- Without width, each pair takes a line. With width, pairs share lines
-- up to that width. Returns the lines and the key highlights as
-- { line, first byte, last byte }.
function M.render(pairs, width)
	local lines, hls = {}, {}
	local line = ""
	for _, p in ipairs(pairs) do
		local item = p[1] .. ": " .. p[2]
		local new_line = line == "" or not width or #line + #SEP + #item + 1 > width
		if new_line then
			if line ~= "" then
				lines[#lines + 1] = line
			end
			line = " "
		else
			line = line .. SEP
		end
		hls[#hls + 1] = { #lines + 1, #line, #line + #p[1] }
		line = line .. item
	end
	if line ~= "" then
		lines[#lines + 1] = line
	end
	return lines, hls
end

-- Writes the pairs into a buffer and colors the keys.
function M.fill(buf, pairs, width)
	local ns = vim.api.nvim_create_namespace("ai_trail_keys")
	local lines, hls = M.render(pairs, width)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	for _, h in ipairs(hls) do
		vim.api.nvim_buf_set_extmark(buf, ns, h[1] - 1, h[2], { end_col = h[3], hl_group = M.HL })
	end
	return #lines
end

return M
