-- :NewJiraTicket <url> - fetch a Jira issue and create a ticket file from
-- it, linked from the current wiki page's '## Tickets' heading. Full Lua
-- port of ft#VimWikiHelpers#MakeTicketFromJira and its helpers, extended
-- to pull in linked issues and their submitted Jira Forms (see
-- lua/vimwiki/jira_forms.lua).
--
-- Requires $JIRA_EMAIL and $JIRA_API_TOKEN in the environment:
--   1. Log into https://id.atlassian.com/manage-profile/security/api-tokens
--      and click "Create API token". Copy it immediately - it's only
--      shown once.
--   2. Export both in your shell profile (.bashrc/.zshrc/etc.):
--        export JIRA_EMAIL="you@example.com"
--        export JIRA_API_TOKEN="<token>"
--      then start a new shell (or `source` the profile) so Neovim
--      inherits the values.
local util = require("vimwiki.util")
local adf = require("vimwiki.adf")

local M = {}

local NO_DESCRIPTION = "*no description*"

-- Returns host, key - or nil, nil if the url doesn't look like a Jira
-- issue link (e.g. https://midwestlabs.atlassian.net/browse/SD-5619).
function M.parse_jira_url(url)
	local host, key = url:match("^https?://([^/]+)/browse/(%w+%-%d+)")
	if not key then
		return nil, nil
	end
	return host, key
end

function M.has_jira_credentials()
	local email = vim.env.JIRA_EMAIL
	local token = vim.env.JIRA_API_TOKEN
	return email ~= nil and email ~= "" and token ~= nil and token ~= ""
end

-- GET a URL with the Jira Basic auth credentials and decode the JSON body.
-- Returns decoded, nil, status on success or nil, error_message, status on
-- failure (status is the HTTP code, or nil if curl itself failed).
--
-- Uses `curl -K -` (config read from stdin) so the URL/auth never show up
-- in a process listing or shell history. `extra_headers` is a list of
-- "Name: value" strings.
function M.fetch_json(url, extra_headers)
	if not M.has_jira_credentials() then
		return nil, "$JIRA_EMAIL and $JIRA_API_TOKEN are not set", nil
	end

	local config_lines = {
		'url = "' .. url .. '"',
		'header = "Accept: application/json"',
	}
	for _, header in ipairs(extra_headers or {}) do
		table.insert(config_lines, 'header = "' .. header .. '"')
	end
	table.insert(config_lines, 'user = "' .. vim.env.JIRA_EMAIL .. ":" .. vim.env.JIRA_API_TOKEN .. '"')
	local curl_config = table.concat(config_lines, "\n") .. "\n"

	-- -w appends the 3-digit HTTP status after the body, so error responses
	-- that are not JSON (or JSON without errorMessages) are still caught.
	local result = vim.system({ "curl", "-s", "-w", "%{http_code}", "-K", "-" }, { stdin = curl_config, text = true })
		:wait(15000)
	if result.code ~= 0 then
		return nil, "curl failed to run (is curl installed and on PATH?)", nil
	end

	local stdout = result.stdout or ""
	local status = tonumber(stdout:sub(-3))
	local body = stdout:sub(1, -4)

	local ok, decoded = pcall(vim.json.decode, body)
	if ok and type(decoded) == "table" and decoded.errorMessages and #decoded.errorMessages > 0 then
		return nil, "Jira error - " .. table.concat(decoded.errorMessages, "; "), status
	end
	if not status or status < 200 or status >= 300 then
		return nil, string.format("HTTP %s from %s", tostring(status), url:gsub("%?.*$", "")), status
	end
	if not ok or type(decoded) ~= "table" then
		return nil, "could not parse the response as JSON", status
	end
	return decoded, nil, status
end

-- `fields` is the comma-separated Jira field list to request. Returns the
-- same triple as fetch_json.
function M.fetch_jira_issue(host, key, fields)
	local api_url = string.format("https://%s/rest/api/3/issue/%s?fields=%s", host, key, fields)
	return M.fetch_json(api_url)
end

-- Keys of every issue linked to `issue` (either direction, any link type),
-- in link order. Returns them as a list of { key = ..., from_summary = false }.
function M.get_issue_link_keys(issue)
	local keys = {}
	local seen = {}
	for _, link in ipairs((issue.fields or {}).issuelinks or {}) do
		for _, side in ipairs({ "inwardIssue", "outwardIssue" }) do
			local linked_key = type(link[side]) == "table" and link[side].key or nil
			if linked_key and not seen[linked_key] then
				seen[linked_key] = true
				table.insert(keys, { key = linked_key, from_summary = false })
			end
		end
	end
	return keys
end

-- Issue links plus any other Jira-key-looking token in the summary (e.g.
-- "ITS-25519 ..."), skipping duplicates and the issue's own key.
function M.get_linked_keys(issue, own_key, summary)
	local keys = M.get_issue_link_keys(issue)
	local seen = { [own_key] = true }
	for _, entry in ipairs(keys) do
		seen[entry.key] = true
	end
	for candidate in summary:gmatch("%f[%w]%u[%u%d]*%-%d+%f[%W]") do
		if not seen[candidate] then
			seen[candidate] = true
			table.insert(keys, { key = candidate, from_summary = true })
		end
	end
	return keys
end

-- Returns the "- Reporter: <name>" bullet for an issue's fields, or nil when
-- Jira has no reporter (anonymous portal request, deleted user, or the field
-- is hidden on that project).
function M.find_reporter_line(fields)
	local reporter = (fields or {}).reporter
	if type(reporter) ~= "table" or not reporter.displayName or reporter.displayName == "" then
		return nil
	end
	return "- Reporter: " .. reporter.displayName
end

-- Builds the "### KEY" section for one linked issue: URL, reporter, description and
-- one block per submitted form. Returns lines, or nil plus an error message
-- if the issue itself could not be fetched (status is passed through so a
-- 404 on a summary-derived key can be told apart from a real failure).
function M.build_linked_ticket_lines(host, key, forms_context)
	local issue, err, status = M.fetch_jira_issue(host, key, "summary,description,reporter")
	if not issue then
		return nil, err, status
	end

	local lines = {
		"### " .. key,
		string.format("- https://%s/browse/%s", host, key),
	}
	local reporter_line = M.find_reporter_line(issue.fields)
	if reporter_line then
		table.insert(lines, reporter_line)
	end
	table.insert(lines, "")
	local description_lines = adf.doc_to_lines_safe((issue.fields or {}).description or {})
	if #description_lines > 0 then
		vim.list_extend(lines, description_lines)
	else
		table.insert(lines, NO_DESCRIPTION)
	end

	local form_lines, forms_err = forms_context:get_submitted_form_lines(key)
	if form_lines then
		if #form_lines > 0 then
			table.insert(lines, "")
			vim.list_extend(lines, form_lines)
		end
	else
		vim.notify(string.format("NewJiraTicket: could not read forms on %s: %s", key, forms_err), vim.log.levels.WARN)
	end
	return lines
end

-- Fetches every linked issue's section. Returns the list of keys to show
-- under "Linked Tickets" and the list of section line-lists to append.
-- Summary-derived keys that Jira says don't exist (404) are dropped, since
-- tokens like document numbers can look like issue keys.
function M.collect_linked_tickets(host, issue, own_key, summary)
	local forms_context = require("vimwiki.jira_forms").new_context(host)
	local link_keys = {}
	local sections = {}
	for _, entry in ipairs(M.get_linked_keys(issue, own_key, summary)) do
		local section, err, status = M.build_linked_ticket_lines(host, entry.key, forms_context)
		if section then
			table.insert(link_keys, entry.key)
			table.insert(sections, section)
		elseif not (entry.from_summary and status == 404) then
			table.insert(link_keys, entry.key)
			vim.notify(string.format("NewJiraTicket: could not fetch %s: %s", entry.key, err), vim.log.levels.WARN)
		end
	end
	return link_keys, sections
end

-- Reuses only the static "## Research / ## Development / ## Go Live" tail
-- of templates/skeleton.md (everything after the START_DATE placeholder),
-- so editing that boilerplate keeps both :NewTicket and :NewJiraTicket in
-- sync. The header/description part is built directly since its shape
-- differs from the plain-text skeleton, and Jira-sourced text can contain
-- characters that would break a substitute-based approach.
function M.build_jira_ticket_lines(
	key,
	summary,
	url,
	reporter_line,
	description_lines,
	host,
	link_keys,
	linked_sections
)
	local template = vim.fn.readfile(util.skeleton_path())
	local date_idx = nil
	for i, line in ipairs(template) do
		if line == "**START_DATE**" then
			date_idx = i
			break
		end
	end

	local boilerplate_tail = {}
	if date_idx then
		for i = date_idx + 1, #template do
			table.insert(boilerplate_tail, template[i])
		end
	end

	-- Built manually rather than via strftime flags: glibc uses '%-m' to
	-- suppress zero-padding while Windows/MSVC uses '%#m', so no single
	-- format string works on both.
	local now = os.date("*t")
	local hour12 = now.hour % 12
	if hour12 == 0 then
		hour12 = 12
	end
	local ampm = now.hour < 12 and "AM" or "PM"
	local creation_time = string.format(
		"%d/%d/%d %d:%02d:%02d %s",
		now.month,
		now.day,
		now.year,
		hour12,
		now.min,
		now.sec,
		ampm
	)

	local lines = {
		string.format("# %s: %s", key, summary),
		"",
		"## Description",
		string.format("- Creation Time: **%s**", creation_time),
		string.format("- %s", url),
	}
	if reporter_line then
		table.insert(lines, reporter_line)
	end
	if #link_keys > 0 then
		table.insert(lines, "- Linked Tickets:")
		for _, link_key in ipairs(link_keys) do
			table.insert(lines, string.format("\t- https://%s/browse/%s", host, link_key))
		end
	end

	table.insert(lines, "")
	if #description_lines > 0 then
		vim.list_extend(lines, description_lines)
	else
		table.insert(lines, NO_DESCRIPTION)
	end

	for _, section in ipairs(linked_sections) do
		table.insert(lines, "")
		vim.list_extend(lines, section)
	end

	-- The skeleton tail starts with its own blank line, so drop any trailing
	-- blanks here to keep exactly one between sections.
	while #lines > 0 and lines[#lines] == "" do
		table.remove(lines)
	end
	vim.list_extend(lines, boilerplate_tail)
	return lines
end

-- :NewJiraTicket https://midwestlabs.atlassian.net/browse/SD-5619
function M.make_ticket_from_jira(url)
	local host, key = M.parse_jira_url(url)
	if not key then
		vim.notify("NewJiraTicket: could not find a Jira issue key in url: " .. url, vim.log.levels.WARN)
		return
	end

	if not M.has_jira_credentials() then
		vim.notify("NewJiraTicket: set $JIRA_EMAIL and $JIRA_API_TOKEN environment variables first.", vim.log.levels.WARN)
		return
	end

	local issue, err = M.fetch_jira_issue(host, key, "summary,description,issuelinks,reporter")
	if not issue then
		vim.notify("NewJiraTicket: " .. err, vim.log.levels.WARN)
		return
	end

	local fields = issue.fields or {}
	local summary = fields.summary or key
	local description_lines = adf.doc_to_lines_safe(fields.description or {})
	local link_keys, linked_sections = M.collect_linked_tickets(host, issue, key, summary)

	local ticket_folder = util.make_ticket_folder(key)
	local ticket_file = string.format("%s/%s.md", ticket_folder, key)
	local ticket_link_path = string.format("/%s/%s", ticket_folder, key)

	util.insert_ticket_link(key, summary, ticket_link_path)

	vim.fn.writefile(
		M.build_jira_ticket_lines(
			key,
			summary,
			url,
			M.find_reporter_line(fields),
			description_lines,
			host,
			link_keys,
			linked_sections
		),
		ticket_file
	)
	vim.cmd("edit ./" .. ticket_file)
end

return M
