return {
	"lewis6991/gitsigns.nvim",
	opts = {
		signcolumn = false,
		on_attach = function(bufnr)
			local gs = require("gitsigns")
			local function map(mode, lhs, rhs, desc) vim.keymap.set(mode, lhs, rhs, { buffer = bufnr, desc = desc }) end

			map("n", "<leader>hs", gs.stage_hunk, "Stage hunk")
			map(
				"v",
				"<leader>hs",
				function() gs.stage_hunk({ vim.fn.line("."), vim.fn.line("v") }) end,
				"Stage selected lines"
			)
			map("n", "<leader>hr", gs.reset_hunk, "Reset hunk")
			map("n", "<leader>ha", gs.stage_buffer, "Stage buffer")
			map("n", "<leader>hx", gs.reset_buffer, "Reset buffer")
			map("n", "<leader>hp", gs.preview_hunk, "Preview hunk")
			map("n", "<leader>hb", function() gs.blame_line({ full = true }) end, "Blame line")
			map("n", "<leader>hf", gs.blame, "Blame file")
			map("n", "<leader>ht", gs.toggle_signs, "Toggle signs")
		end,
	},
}
