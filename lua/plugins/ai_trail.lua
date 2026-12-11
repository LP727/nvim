local function marks() return require("ai_trail.marks") end

return {
	dir = vim.fn.stdpath("config") .. "/local/ai-trail.nvim",
	name = "ai-trail.nvim",
	main = "ai_trail",
	dependencies = { "folke/snacks.nvim" },
	cmd = "AiTrail",
	opts = {},
	keys = {
		{ "<leader>aa", "<cmd>AiTrail review<cr>", desc = "Review AI edits by commit or prompt" },
		{ "<leader>ap", "<cmd>AiTrail prompts<cr>", desc = "AI prompts of the last session" },
		{ "<leader>ae", "<cmd>AiTrail edits<cr>", desc = "AI edits of the last session" },
		{ "<leader>ac", "<cmd>AiTrail commits<cr>", desc = "Commits with AI edits" },
		{ "<leader>as", "<cmd>AiTrail sessions<cr>", desc = "AI sessions in this folder" },
		{ "<leader>aS", "<cmd>AiTrail sessions all<cr>", desc = "AI sessions anywhere" },
		{ "<leader>am", "<cmd>AiTrail marks<cr>", desc = "Toggle AI hunk marks" },
		{ "<leader>ao", "<cmd>AiTrail overlay<cr>", desc = "Toggle lines removed by AI" },
		{ "<leader>ad", "<cmd>AiTrail compare<cr>", desc = "File before and after AI edits" },
		{ "]e", function() marks().jump(true) end, desc = "Next AI hunk" },
		{ "[e", function() marks().jump(false) end, desc = "Previous AI hunk" },
	},
}
