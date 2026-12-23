-- Text of the turn headers (`You [...]`, `Claude [...]`), from the templates
-- in `config.options.headers`, else the session format's own defaults:
--
--   headers = { agent = '%title% %model% %effort% %mode% %datetime%' }
--
-- The values are those of the moment the prompt is sent.

local M = {}

--- How each `%name%` is computed. `time` is the format's `now()`.
---@type table<string, fun(s: agent.Session, time: string): string?>
local fields = {
  title = function(s)
    return s.profile.title or s.profile_name
  end,
  profile = function(s)
    return s.profile_name
  end,
  label = function(s)
    return s.profile.label or s.profile_name
  end,
  model = function(s)
    return s:model_name()
  end,
  effort = function(s)
    return s:option_label('thought_level')
  end,
  mode = function(s)
    return s:option_label('mode')
  end,
  datetime = function(_, time)
    return time
  end,
}

--- Check a template: true, or false and what is wrong with it.
---@return boolean ok, string? message
function M.check(template)
  if type(template) ~= 'string' then
    return false, 'expected a string'
  end
  for name in template:gmatch('%%(%w+)%%') do
    if not fields[name] then
      local names = vim.tbl_keys(fields)
      table.sort(names)
      return false, ('unknown %%%s%%, use: %%%s%%'):format(name, table.concat(names, '%, %'))
    end
  end
  return true
end

--- Header text of a turn. Empty values leave no extra space behind.
---@param session agent.Session
---@param role 'user'|'agent'
---@param time string
function M.text(session, role, time)
  local template = require('acp_agent.config').options.headers[role] or session.format.headers[role]
  local text = template:gsub('%%(%w+)%%', function(name)
    return fields[name] and (fields[name](session, time) or '')
  end)
  return vim.trim((text:gsub('%s+', ' ')))
end

return M
