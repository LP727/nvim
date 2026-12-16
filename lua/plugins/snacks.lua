-- Stack of jump origins (tab, window, cursor). Every picker jump pushes where it started
-- (in-file or cross-tab), and `gb` pops one step at a time.
local history = {}

local function push_origin(picker)
	local win = picker.main
	if not (win and vim.api.nvim_win_is_valid(win)) then
		return
	end
	table.insert(history, {
		win = win,
		tab = vim.api.nvim_win_get_tabpage(win),
		pos = vim.api.nvim_win_get_cursor(win),
	})
	if #history > 100 then
		table.remove(history, 1)
	end
end

local function go_back()
	while #history > 0 do
		local target = table.remove(history)
		if vim.api.nvim_win_is_valid(target.win) then
			vim.api.nvim_set_current_tabpage(target.tab)
			vim.api.nvim_set_current_win(target.win)
			local last = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(target.win))
			pcall(vim.api.nvim_win_set_cursor, target.win, { math.min(target.pos[1], last), target.pos[2] })
			return
		end
	end
end

return {
	"folke/snacks.nvim",
	priority = 1000,
	lazy = false,
	---@type snacks.Config
	opts = {
		-- your configuration comes here
		-- or leave it empty to use the default settings
		-- refer to the configuration section below
		bigfile = { enabled = true },
		dashboard = { enabled = true },
		explorer = { enabled = true },
		indent = { enabled = true },
		input = { enabled = true },
		picker = {
			enabled = true,
			confirm = { push_origin, "tabdrop" },
		},
		notifier = { enabled = true },
		quickfile = { enabled = true },
		scope = { enabled = true },
		scroll = { enabled = true },
		statuscolumn = { enabled = true },
		words = { enabled = true },
	},
	keys = {
		-- Top Pickers & Explorer
		{ "<leader><space>", function() Snacks.picker.smart() end, desc = "Smart Find Files" },
		{ "<leader>,", function() Snacks.picker.buffers() end, desc = "Buffers" },
		{ "<leader>/", function() Snacks.picker.grep() end, desc = "Grep" },
		{ "<leader>:", function() Snacks.picker.command_history() end, desc = "Command History" },
		{ "<leader>n", function() Snacks.picker.notifications() end, desc = "Notification History" },
		{ "<leader>e", function() Snacks.explorer() end, desc = "File Explorer" },
		-- find
		{ "<leader>fb", function() Snacks.picker.buffers() end, desc = "Buffers" },
		{
			"<leader>fc",
			function() Snacks.picker.files({ cwd = vim.fn.stdpath("config") }) end,
			desc = "Find Config File",
		},
		{ "<leader>ff", function() Snacks.picker.files() end, desc = "Find Files" },
		{ "<leader>fp", function() Snacks.picker.projects() end, desc = "Projects" },
		{ "<leader>fr", function() Snacks.picker.recent() end, desc = "Recent" },
		-- search
		{ '<leader>s"', function() Snacks.picker.registers() end, desc = "Registers" },
		{ "<leader>s/", function() Snacks.picker.search_history() end, desc = "Search History" },
		{ "<leader>sa", function() Snacks.picker.autocmds() end, desc = "Autocmds" },
		{ "<leader>sb", function() Snacks.picker.lines() end, desc = "Buffer Lines" },
		{ "<leader>sc", function() Snacks.picker.command_history() end, desc = "Command History" },
		{ "<leader>sC", function() Snacks.picker.commands() end, desc = "Commands" },
		-- LSP
		{ "gd", function() Snacks.picker.lsp_definitions() end, desc = "Goto Definition" },
		{ "gD", function() Snacks.picker.lsp_declarations() end, desc = "Goto Declaration" },
		{
			"gr",
			function() Snacks.picker.lsp_references() end,
			nowait = true,
			desc = "References",
		},
		{ "gI", function() Snacks.picker.lsp_implementations() end, desc = "Goto Implementation" },
		{ "gy", function() Snacks.picker.lsp_type_definitions() end, desc = "Goto T[y]pe Definition" },
		{ "gai", function() Snacks.picker.lsp_incoming_calls() end, desc = "C[a]lls Incoming" },
		{ "gao", function() Snacks.picker.lsp_outgoing_calls() end, desc = "C[a]lls Outgoing" },
		{ "gb", go_back, desc = "Go back" },
		-- others
		{ "<leader>n", function() Snacks.notifier.show_history() end, desc = "Notification History" },
		{ "<leader>rr", function() vim.cmd.RustLsp("run") end, desc = "Rust run", ft = "rust" },
		{ "<leader>gg", function() Snacks.lazygit() end, desc = "Lazygit" },
		{
			"<leader>rx",
			function()
				for _, buf in ipairs(vim.api.nvim_list_bufs()) do
					if vim.bo[buf].buftype == "terminal" then
						vim.api.nvim_buf_delete(buf, { force = true })
					end
				end
			end,
			desc = "Kill terminals",
			ft = "rust",
		},
	},
}
