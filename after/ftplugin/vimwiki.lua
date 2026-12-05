-- Runs after vimwiki's own ftplugin, so changes here override its mappings.

-- Move vimwiki's buffer-local `gl*` list mappings under <Leader>vw*, and the
-- whole-list `gL*` variants under <Leader>vW*. Its plain
-- `gl` (<Plug>VimwikiRemoveSingleCB) shadowed the global Helix-style `gl`
-- (line end, lua/config/keymaps.lua), and the longer `gl*` ones made `gl`
-- wait 'timeoutlen' for a possible longer match. With all of them removed,
-- the global `gl` applies unchanged.
local moved = {
	"gl", "glx", "gln", "glp", "gll", "glh", "glr", "gl-", "gl*", "gl+", "gl1",
	"gL", "gLl", "gLL", "gLh", "gLH", "gLr", "gLR", "gL-", "gL*", "gL+", "gL1",
}
for _, lhs in ipairs(moved) do
	for _, mode in ipairs({ "n", "x", "s", "o" }) do
		pcall(vim.keymap.del, mode, lhs, { buffer = true })
	end
end

local function map_plug(modes, lhs, plug, desc)
	vim.keymap.set(modes, lhs, "<Plug>" .. plug, { buffer = true, remap = true, desc = "Vimwiki: " .. desc })
end

-- Checkboxes
map_plug("n", "<Leader>vwc", "VimwikiRemoveSingleCB", "remove checkbox")
map_plug({ "n", "x" }, "<Leader>vwx", "VimwikiToggleRejectedListItem", "toggle rejected checkbox")
map_plug({ "n", "x" }, "<Leader>vwn", "VimwikiIncrementListItem", "advance checkbox progress")
map_plug({ "n", "x" }, "<Leader>vwp", "VimwikiDecrementListItem", "regress checkbox progress")

-- Indent (<Leader>vwh is taken by "open wiki home" in lua/plugins/wiki.lua)
map_plug("n", "<Leader>vw>", "VimwikiIncreaseLvlSingleItem", "indent list item")
map_plug("n", "<Leader>vw<", "VimwikiDecreaseLvlSingleItem", "outdent list item")

-- Renumber
map_plug("n", "<Leader>vwr", "VimwikiRenumberList", "renumber list")

-- Bullet symbols
for lhs_suffix, symbol in pairs({ ["-"] = "-", ["*"] = "*", ["+"] = "+", ["1"] = "1." }) do
	vim.keymap.set(
		{ "n", "x" },
		"<Leader>vw" .. lhs_suffix,
		":VimwikiChangeSymbolTo " .. symbol .. "<CR>",
		{ buffer = true, silent = true, desc = "Vimwiki: change bullet to " .. symbol }
	)
	vim.keymap.set(
		{ "n", "x" },
		"<Leader>vW" .. lhs_suffix,
		":VimwikiChangeSymbolInListTo " .. symbol .. "<CR>",
		{ buffer = true, silent = true, desc = "Vimwiki: change whole list's bullets to " .. symbol }
	)
end

-- Whole-list / whole-item variants
map_plug("n", "<Leader>vWc", "VimwikiRemoveCBInList", "remove all checkboxes in list")
map_plug("n", "<Leader>vW>", "VimwikiIncreaseLvlWholeItem", "indent item and children")
map_plug("n", "<Leader>vW<", "VimwikiDecreaseLvlWholeItem", "outdent item and children")
map_plug("n", "<Leader>vWr", "VimwikiRenumberAllLists", "renumber all lists")
