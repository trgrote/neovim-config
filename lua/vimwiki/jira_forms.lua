-- Jira Forms (ProForma) -> markdown lines for :NewJiraTicket. Reads the
-- submitted forms on an issue through the Forms REST API (read-only GETs)
-- and renders each as a "#### <form name>" block of "**<question>**"
-- followed by its answer, in the order the form lays the questions out.
-- Question help text is never rendered, and questions in sections hidden
-- by the form's show/hide conditions are skipped.
--
-- The Forms API lives on api.atlassian.com, addressed by the site's cloud
-- id, and is still flagged experimental (hence the X-ExperimentalApi
-- header). It uses the same $JIRA_EMAIL/$JIRA_API_TOKEN Basic auth as the
-- rest of lua/vimwiki/jira.lua.
local adf = require("vimwiki.adf")

local M = {}

local FORMS_HEADERS = { "X-ExperimentalApi: opt-in" }

local Context = {}
Context.__index = Context

-- One context per :NewJiraTicket run, so the cloud id is fetched at most
-- once no matter how many linked issues there are.
function M.new_context(host)
	return setmetatable({ host = host, cloud_id = nil }, Context)
end

local function is_table(x)
	return type(x) == "table"
end

local function split_lines(text)
	return vim.split(text, "\n", { plain = true })
end

function Context:fetch_cloud_id()
	if self.cloud_id then
		return self.cloud_id
	end
	local jira = require("vimwiki.jira")
	local tenant, err = jira.fetch_json(string.format("https://%s/_edge/tenant_info", self.host))
	if not tenant then
		return nil, err
	end
	if type(tenant.cloudId) ~= "string" or tenant.cloudId == "" then
		return nil, "tenant_info had no cloudId"
	end
	self.cloud_id = tenant.cloudId
	return self.cloud_id
end

function Context:fetch_forms_json(path)
	local cloud_id, err = self:fetch_cloud_id()
	if not cloud_id then
		return nil, err
	end
	local url = string.format("https://api.atlassian.com/jira/forms/cloud/%s/%s", cloud_id, path)
	return require("vimwiki.jira").fetch_json(url, FORMS_HEADERS)
end

-- Walks the layout ADF docs in document order and returns the question ids
-- as a list of { id = "<question id>", section = "<section key>" | nil }.
-- layout[1] holds the questions outside any section; layout[n + 1] holds
-- those of section "n".
function M.get_question_order(design)
	local order = {}
	local function walk(node, section)
		if not is_table(node) then
			return
		end
		if node.type == "extension" and is_table(node.attrs) and is_table(node.attrs.parameters) then
			local id = node.attrs.parameters.id
			if id ~= nil and id ~= vim.NIL then
				table.insert(order, { id = tostring(id), section = section })
			end
		end
		if is_table(node.content) then
			for _, child in ipairs(node.content) do
				walk(child, section)
			end
		end
	end
	for i, doc in ipairs(is_table(design.layout) and design.layout or {}) do
		walk(doc, i > 1 and tostring(i - 1) or nil)
	end
	return order
end

local function has_any_choice(answer, choice_ids)
	if not is_table(answer) or not is_table(answer.choices) then
		return false
	end
	for _, chosen in ipairs(answer.choices) do
		for _, wanted in ipairs(choice_ids) do
			if tostring(chosen) == tostring(wanted) then
				return true
			end
		end
	end
	return false
end

-- A "show" condition holds when every question it names has one of the
-- listed choices selected. Returns nil for condition shapes it doesn't
-- understand, so the caller can fall back to showing the section.
local function is_condition_met(condition, answers)
	if not is_table(condition) or not is_table(condition.o) or condition.o.t ~= "sh" then
		return nil
	end
	local input = is_table(condition.i) and is_table(condition.i.co) and condition.i.co.cIds
	if not is_table(input) then
		return nil
	end
	for question_id, choice_ids in pairs(input) do
		if not is_table(choice_ids) or not has_any_choice(answers[question_id], choice_ids) then
			return false
		end
	end
	return true
end

-- A section with show conditions is visible when any of them is met.
-- Sections without conditions, or with conditions this module can't
-- evaluate, are treated as visible.
function M.is_section_visible(design, section_key, answers)
	if not section_key then
		return true
	end
	local section = is_table(design.sections) and design.sections[section_key] or nil
	if not is_table(section) or not is_table(section.conditions) or #section.conditions == 0 then
		return true
	end
	for _, condition_id in ipairs(section.conditions) do
		local condition = is_table(design.conditions) and design.conditions[tostring(condition_id)] or nil
		local met = is_condition_met(condition, answers)
		if met == nil or met then
			return true
		end
	end
	return false
end

local function find_choice_label(question, choice_id)
	for _, choice in ipairs(is_table(question.choices) and question.choices or {}) do
		if is_table(choice) and tostring(choice.id) == tostring(choice_id) then
			return choice.label
		end
	end
	return nil
end

local function is_nonempty_string(x)
	return type(x) == "string" and vim.trim(x) ~= ""
end

-- Answer -> markdown lines, or {} if the answer is empty or a shape this
-- module doesn't render.
function M.get_answer_lines(question, answer)
	if not is_table(answer) then
		return {}
	end

	if is_table(answer.choices) and #answer.choices > 0 then
		local labels = {}
		for _, choice_id in ipairs(answer.choices) do
			table.insert(labels, find_choice_label(question, choice_id) or tostring(choice_id))
		end
		if is_nonempty_string(answer.text) then
			table.insert(labels, answer.text)
		end
		return { table.concat(labels, ", ") }
	end

	if is_table(answer.adf) then
		return adf.doc_to_lines_safe(answer.adf)
	end

	if is_nonempty_string(answer.text) then
		return split_lines(answer.text)
	end

	if is_table(answer.files) and #answer.files > 0 then
		local names = {}
		for _, file in ipairs(answer.files) do
			if is_table(file) and is_nonempty_string(file.name) then
				table.insert(names, file.name)
			end
		end
		return names
	end

	local when = {}
	for _, field in ipairs({ "date", "time" }) do
		if is_nonempty_string(answer[field]) then
			table.insert(when, answer[field])
		end
	end
	if #when > 0 then
		return { table.concat(when, " ") }
	end

	return {}
end

-- One form (the GET .../form/{id} response) -> "#### <name>" block lines.
function M.build_form_lines(name, form)
	local design = is_table(form.design) and form.design or {}
	local answers = is_table(form.state) and is_table(form.state.answers) and form.state.answers or {}
	local questions = is_table(design.questions) and design.questions or {}

	local lines = { "#### " .. name }
	for _, entry in ipairs(M.get_question_order(design)) do
		local question = questions[entry.id]
		if is_table(question) and M.is_section_visible(design, entry.section, answers) then
			local answer_lines = M.get_answer_lines(question, answers[entry.id])
			while #answer_lines > 0 and vim.trim(answer_lines[#answer_lines]) == "" do
				table.remove(answer_lines)
			end
			if #answer_lines > 0 then
				table.insert(lines, string.format("**%s**", question.label or entry.id))
				vim.list_extend(lines, answer_lines)
				table.insert(lines, "")
			end
		end
	end
	while lines[#lines] == "" do
		table.remove(lines)
	end
	return lines
end

-- All submitted forms on an issue, as one list of lines with a blank line
-- between forms. Returns {} if there are none, or nil plus an error message
-- if any forms call fails.
function Context:get_submitted_form_lines(key)
	local forms, err = self:fetch_forms_json(string.format("issue/%s/form", key))
	if not forms then
		return nil, err
	end

	local lines = {}
	for _, summary in ipairs(vim.islist(forms) and forms or {}) do
		if is_table(summary) and summary.submitted == true and summary.id then
			local form, form_err = self:fetch_forms_json(string.format("issue/%s/form/%s", key, summary.id))
			if not form then
				return nil, form_err
			end
			if #lines > 0 then
				table.insert(lines, "")
			end
			vim.list_extend(lines, M.build_form_lines(summary.name or "Form", form))
		end
	end
	return lines
end

return M
