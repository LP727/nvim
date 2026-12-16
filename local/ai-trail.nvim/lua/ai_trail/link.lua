-- Links a Claude Code session to the nvim that shows its code.
--
-- A link is a file named after the session, holding the nvim's server
-- address. bin/ai-trail-open reads it, so the session's trails come back
-- to that nvim.
local M = {}

-- Returns the folder that holds the links.
function M.dir() return (vim.env.XDG_RUNTIME_DIR or "/tmp") .. "/ai-trail/sessions" end

-- Records this nvim as the one that shows a session's code.
--
-- A session ID holds letters, digits and dashes only. Any other ID, or an
-- nvim without a server address, records nothing.
function M.remember(session)
	if type(session) ~= "string" or not session:match("^[%w-]+$") or vim.v.servername == "" then
		return
	end
	vim.fn.mkdir(M.dir(), "p")
	vim.fn.writefile({ vim.v.servername }, M.dir() .. "/" .. session)
end

return M
