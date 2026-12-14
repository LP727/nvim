-- Lays out files as a folder tree, for the review's file list.
local M = {}

-- Builds the tree of entries { rel, file, add, del }. An entry with a
-- label shows it in place of the counts.
--
-- A folder whose only child is one folder is merged with it, so a chain
-- such as src/crypto/ takes one line.
function M.build(entries)
	local root = { name = "", path = "", dirs = {}, files = {} }
	for _, e in ipairs(entries) do
		local node = root
		local parts = vim.split(e.rel, "/", { plain = true })
		for i = 1, #parts - 1 do
			local name = parts[i]
			if not node.dirs[name] then
				local path = node.path == "" and name or (node.path .. "/" .. name)
				node.dirs[name] = { name = name, path = path, dirs = {}, files = {} }
			end
			node = node.dirs[name]
		end
		node.files[#node.files + 1] = vim.tbl_extend("force", e, { name = parts[#parts] })
	end

	local function compress(node)
		local dirs = {}
		for _, child in pairs(node.dirs) do
			while #child.files == 0 and vim.tbl_count(child.dirs) == 1 do
				local _, only = next(child.dirs)
				only.name = child.name .. "/" .. only.name
				child = only
			end
			compress(child)
			dirs[child.name] = child
		end
		node.dirs = dirs
	end
	compress(root)
	return root
end

-- Renders the tree, folders first, each level sorted by name.
--
-- collapsed holds the paths of the folded folders. Returns the lines, the
-- item of each line ({ dir = path } or { file = path }) and the
-- highlights as { line, first byte, last byte, group }.
function M.render(root, collapsed)
	local lines, items, hls = {}, {}, {}
	local function walk(node, depth)
		local indent = string.rep("  ", depth)
		local names = vim.tbl_keys(node.dirs)
		table.sort(names)
		for _, name in ipairs(names) do
			local d = node.dirs[name]
			local open = not collapsed[d.path]
			lines[#lines + 1] = indent .. (open and "▾ " or "▸ ") .. d.name .. "/"
			items[#items + 1] = { dir = d.path }
			hls[#hls + 1] = { #lines, #indent, #lines[#lines], "Directory" }
			if open then
				walk(d, depth + 1)
			end
		end
		local files = vim.list_slice(node.files)
		table.sort(files, function(a, b) return a.name < b.name end)
		for _, f in ipairs(files) do
			local head = indent .. "  " .. f.name .. "  "
			local add, del = "+" .. f.add, "-" .. f.del
			items[#items + 1] = { file = f.file }
			if f.label then
				lines[#lines + 1] = head .. f.label
				hls[#hls + 1] = { #lines, #head, #lines[#lines], "AiTrailSpot" }
			else
				lines[#lines + 1] = head .. add .. " " .. del
				hls[#hls + 1] = { #lines, #head, #head + #add, "Added" }
				hls[#hls + 1] = { #lines, #head + #add + 1, #lines[#lines], "Removed" }
			end
			if f.gone then
				local from = #lines[#lines]
				lines[#lines] = lines[#lines] .. "  removed"
				hls[#hls + 1] = { #lines, from + 2, #lines[#lines], "Comment" }
			end
		end
	end
	walk(root, 0)
	return lines, items, hls
end

-- Returns the files in the order the unfolded tree shows them.
function M.order(root)
	local _, items = M.render(root, {})
	local out = {}
	for _, it in ipairs(items) do
		if it.file then
			out[#out + 1] = it.file
		end
	end
	return out
end

return M
