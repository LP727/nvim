return {
	dir = vim.fn.stdpath("config") .. "/local/ai-trail.nvim",
	name = "ai-trail.nvim",
	main = "ai_trail",
	dependencies = { "folke/snacks.nvim" },
	cmd = "AiTrail",
	opts = {},
	keys = {
		{ "<leader>ap", "<cmd>AiTrail prompts<cr>", desc = "AI prompts of the last session" },
		{ "<leader>ae", "<cmd>AiTrail edits<cr>", desc = "AI edits of the last session" },
		{ "<leader>as", "<cmd>AiTrail sessions<cr>", desc = "AI sessions in this folder" },
		{ "<leader>aS", "<cmd>AiTrail sessions all<cr>", desc = "AI sessions anywhere" },
	},
}
