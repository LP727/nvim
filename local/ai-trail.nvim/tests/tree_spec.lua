-- Checks the file tree of the review.
local Tree = require("ai_trail.tree")

local root = Tree.build({
	{ rel = "src/crypto/a.c", file = "/r/src/crypto/a.c", add = 3, del = 1 },
	{ rel = "src/crypto/b.c", file = "/r/src/crypto/b.c", add = 1, del = 0 },
	{ rel = "src/main.c", file = "/r/src/main.c", add = 2, del = 2 },
	{ rel = "docs/deep/only/x.md", file = "/r/docs/deep/only/x.md", add = 5, del = 0 },
	{ rel = "README.md", file = "/r/README.md", add = 1, del = 1 },
})
local lines, items, hls = Tree.render(root, {})
check("folders first, chains merged, files last", lines, {
	"▾ docs/deep/only/",
	"    x.md  +5 -0",
	"▾ src/",
	"  ▾ crypto/",
	"      a.c  +3 -1",
	"      b.c  +1 -0",
	"    main.c  +2 -2",
	"  README.md  +1 -1",
})
check("a folder line names its path", items[3], { dir = "src" })
check("a file line names its file", items[5], { file = "/r/src/crypto/a.c" })
check("added count is green", hls[#hls - 1], { 8, 13, 15, "Added" })
check("removed count is red", hls[#hls], { 8, 16, 18, "Removed" })
check("files follow the tree order", Tree.order(root), {
	"/r/docs/deep/only/x.md",
	"/r/src/crypto/a.c",
	"/r/src/crypto/b.c",
	"/r/src/main.c",
	"/r/README.md",
})
local folded = Tree.render(root, { ["src/crypto"] = true })
check("a folded folder hides its files", folded[4], "  ▸ crypto/")
check("the next line follows the fold", folded[5], "    main.c  +2 -2")

local gone = Tree.render(Tree.build({ { rel = "old.c", file = "/r/old.c", add = 2, del = 0, gone = true } }), {})
check("a removed file says so", gone, { "  old.c  +2 -0  removed" })
