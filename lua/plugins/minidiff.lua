return {
	"nvim-mini/mini.diff",
	lazy = false,
	version = false,
	opts = {
		mappings = { reset = "", goto_first = "", goto_last = "" },
	},
	keys = {
		{ "<leader>go", function() require("mini.diff").toggle_overlay() end, desc = "Diff overlay" },
		{
			"<leader>gc",
			function()
				local dir, name = vim.fn.expand("%:p:h"), vim.fn.expand("%:t")
				local rev = "HEAD~" .. math.max(vim.v.count, 1)
				local old = vim.fn.systemlist({ "git", "-C", dir, "show", rev .. ":./" .. name })
				-- A file created by the compared commits has no older version: diff against empty.
				if vim.v.shell_error ~= 0 then
					old = {}
				end
				require("mini.diff").set_ref_text(0, old)
			end,
			desc = "Diff against N commits back",
		},
		{
			"<leader>gi",
			function()
				require("mini.diff").disable(0)
				require("mini.diff").enable(0)
			end,
			desc = "Diff against index again",
		},
	},
}
