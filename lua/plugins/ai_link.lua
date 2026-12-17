local function marks() return require("ai_link.marks") end

return {
	url = "git@gitlab.anyonsys.dev:lpbeliveau/ai-link.nvim.git",
	name = "ai-link.nvim",
	main = "ai_link",
	dependencies = { "folke/snacks.nvim" },
	cmd = "AiLink",
	opts = {},
	keys = {
		{ "<leader>aa", "<cmd>AiLink review<cr>", desc = "Review AI edits by commit or prompt" },
		{ "<leader>ap", "<cmd>AiLink prompts<cr>", desc = "AI prompts of the last session" },
		{ "<leader>ae", "<cmd>AiLink edits<cr>", desc = "AI edits of the last session" },
		{ "<leader>ac", "<cmd>AiLink commits<cr>", desc = "Commits with AI edits" },
		{ "<leader>as", "<cmd>AiLink sessions<cr>", desc = "AI sessions in this folder" },
		{ "<leader>aS", "<cmd>AiLink sessions all<cr>", desc = "AI sessions anywhere" },
		{ "<leader>am", "<cmd>AiLink marks<cr>", desc = "Toggle AI hunk marks" },
		{ "<leader>ao", "<cmd>AiLink overlay<cr>", desc = "Toggle lines removed by AI" },
		{ "<leader>ad", "<cmd>AiLink compare<cr>", desc = "File before and after AI edits" },
		{ "]e", function() marks().jump(true) end, desc = "Next AI hunk" },
		{ "[e", function() marks().jump(false) end, desc = "Previous AI hunk" },
	},
}
