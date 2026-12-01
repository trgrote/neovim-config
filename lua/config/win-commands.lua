-- Windows-only commands - a no-op on other platforms, since these all shell
-- out to Windows-specific executables with no cross-platform equivalent.
if vim.fn.has("win32") ~= 1 then
	return
end

-- Open Windows File Explorer at the current buffer's file, with the file
-- selected.
vim.api.nvim_create_user_command("ShowInExplorer", function()
	local path = vim.api.nvim_buf_get_name(0)
	if path == "" then
		vim.notify("Buffer has no file", vim.log.levels.ERROR)
		return
	end

	-- /select, and the path must form a single argument with no space in
	-- between, or explorer opens the path instead of selecting it. Pass an
	-- argv list rather than a string so it bypasses 'shell': under PowerShell
	-- (see terminal.lua) the comma splits the string into an array.
	--
	-- Launch through `cmd /c start` rather than running explorer.exe directly:
	-- jobstart() always spawns with SW_HIDE, and explorer honors that, so its
	-- window is created invisible. `start` launches it with a normal show state.
	-- The empty "" is start's window-title argument.
	local winpath = path:gsub("/", "\\")
	vim.fn.jobstart({ "cmd.exe", "/c", "start", "", "explorer.exe", "/select," .. winpath }, { detach = true })
end, {})

-- Open a PowerShell instance in the current buffer's directory. An optional
-- argument is run immediately in the new instance (e.g. `:OpenInPowershell claude`).
vim.api.nvim_create_user_command("OpenInPowershell", function(opts)
	local path = vim.api.nvim_buf_get_name(0)
	if path == "" then
		vim.notify("Buffer has no file", vim.log.levels.ERROR)
		return
	end

	local dir = vim.fn.fnamemodify(path, ":h")
	local cmd = { "cmd.exe", "/c", "start", "powershell.exe" }
	if opts.args ~= "" then
		-- -NoExit keeps the window open after the command finishes.
		vim.list_extend(cmd, { "-NoExit", "-Command", opts.args })
	end
	vim.fn.jobstart(cmd, { detach = true, cwd = dir })
end, { nargs = "*" })
