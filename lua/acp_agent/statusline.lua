-- Statusline helpers. Each text helper returns a string for the current
-- session ('' when there is nothing to show), with `%` escaped, so it can go
-- straight into 'statusline', a lualine/heirline component or a winbar:
--
--   local agent = require('acp_agent.statusline')
--   -- lualine
--   lualine_x = { { agent.model, cond = agent.is_chat }, { agent.activity, cond = agent.is_chat } }
--   -- plain 'statusline'
--   "%{%v:lua.require'acp_agent.statusline'.usage()%}"
--
-- The current session is the one of the current buffer (transcript or
-- prompt), else the current tab's, else the last used one. A statusline is
-- drawn with its own window's buffer as the current buffer, so every chat
-- window shows its own session. `data()` gives the raw values to format
-- yourself.

local M = {}

local function current()
  return require('acp_agent.session').current()
end

local function escape(text)
  return (text:gsub('%%', '%%%%'))
end

--- `2h13m`, `45m`
local function duration(seconds)
  local minutes = math.max(0, math.ceil(seconds / 60))
  if minutes < 60 then
    return ('%dm'):format(minutes)
  end
  return ('%dh%02dm'):format(math.floor(minutes / 60), minutes % 60)
end

M.duration = duration

-- ---------------------------------------------------------------------------
-- Raw values
-- ---------------------------------------------------------------------------

---@class acp_agent.StatuslineData
---@field profile string Profile name (`claude`)
---@field label string Profile label (`personal`)
---@field model? string Model name (`Opus 5.5`)
---@field effort? string Effort value (`high`)
---@field mode? string Mode display name (`Manual`, `Auto`, `Plan`, ...)
---@field queued integer Prompts waiting in the queue
---@field status string `Working`, `Starting`, `Waiting for you`, `Idle` or `Stopped`
---@field busy boolean The agent is working, starting or waiting for an answer
---@field spinner string Current spinner frame
---@field context? { used: integer, size?: integer, percent?: integer }
---@field limits table<string, { percent: integer, resets_in?: integer }> `five_hour`, `seven_day` (when known)
---@field todos? { done: integer, total: integer } The agent's todo plan
---@field title? string Session title
---@field file? string Session file (full path), nil before the first prompt
---@field cwd string Folder the agent works in

--- How each field of the data is computed from the session.
---@type table<string, fun(s: agent.Session): any>
local fields = {
  profile = function(s)
    return s.profile_name
  end,
  label = function(s)
    return s.profile and s.profile.label or s.profile_name
  end,
  model = function(s)
    return s:model_name()
  end,
  effort = function(s)
    local option = s:config_option('thought_level')
    return option and option.currentValue or nil
  end,
  mode = function(s)
    return s:option_label('mode')
  end,
  queued = function(s)
    return #s.queue
  end,
  status = function(s)
    return s:activity() or (s.status == 'error' and 'Stopped' or 'Idle')
  end,
  busy = function(s)
    return s:activity() ~= nil
  end,
  spinner = function(s)
    return s.chat:spinner_icon()
  end,
  context = function(s)
    return s:context_usage()
  end,
  limits = function(s)
    return s:rate_limits()
  end,
  todos = function(s)
    if not (s.plan and #s.plan > 0) then
      return nil
    end
    local done = #vim.tbl_filter(function(entry)
      return entry.status == 'completed'
    end, s.plan)
    return { done = done, total = #s.plan }
  end,
  title = function(s)
    return s.chat:title()
  end,
  file = function(s)
    return s.chat:has_file() and vim.api.nvim_buf_get_name(s.chat.buf) or nil
  end,
  cwd = function(s)
    return s.cwd
  end,
}

--- The data of `s`, each field computed when first read. The helpers below
--- each need one or two fields; the title alone reads the file header.
local function lazy(s)
  return setmetatable({}, {
    __index = function(data, name)
      local field = fields[name]
      if not field then
        return nil
      end
      local value = field(s)
      rawset(data, name, value)
      return value
    end,
  })
end

--- Raw values of the current session, nil without one.
---@return acp_agent.StatuslineData?
function M.data()
  local s = current()
  if not s then
    return nil
  end
  local data = {}
  for name, field in pairs(fields) do
    data[name] = field(s)
  end
  return data
end

-- ---------------------------------------------------------------------------
-- Text helpers
-- ---------------------------------------------------------------------------

--- Whether `buf` (default: the current buffer) is a chat buffer (transcript
--- or prompt). Handy as a `cond` for statusline components.
function M.is_chat(buf)
  return vim.b[buf or 0].agent_session ~= nil
end

--- Whether there is a session to show (in a chat, or anywhere once one ran).
function M.has_session()
  return current() ~= nil
end

--- The data the helpers share while M.parts() runs, so a statusline computes
--- each field once. Only for that call: state may change right after, and
--- the next redraw must see it.
local shared = nil

--- Helper from a function of the data; '' without a session or a value.
local function text(fn)
  return function()
    local data = shared
    if not data then
      local s = current()
      data = s and lazy(s)
    end
    local value = data and fn(data)
    return value and value ~= '' and escape(value) or ''
  end
end

--- `claude`
M.profile = text(function(d)
  return d.profile
end)

--- `personal` (the profile's label)
M.label = text(function(d)
  return d.label
end)

--- `Opus 5.5`
M.model = text(function(d)
  return d.model
end)

--- `high`
M.effort = text(function(d)
  return d.effort
end)

--- `Manual`, `Auto`, `Accept edits`, `Plan`, `Bypass permissions`
M.mode = text(function(d)
  return d.mode
end)

--- `󰒲 2 queued`, '' with an empty queue.
M.queue = text(function(d)
  return d.queued > 0 and ('󰒲 %d queued'):format(d.queued) or nil
end)

--- `Working`, `Starting`, `Waiting for you`, `Idle` or `Stopped`
M.status = text(function(d)
  return d.status
end)

--- `⠋ Working` while the agent works, starts or waits for you; `disconnected`
--- when the agent stopped; '' when idle.
M.activity = text(function(d)
  if d.status == 'Stopped' then
    return 'disconnected'
  end
  return d.busy and (d.spinner .. ' ' .. d.status) or nil
end)

--- `3/5`: done and total items of the agent's todo plan.
M.todos = text(function(d)
  return d.todos and ('%d/%d'):format(d.todos.done, d.todos.total) or nil
end)

--- `ctx 20k (2%)`
M.context = text(function(d)
  local ctx = d.context
  if not ctx then
    return nil
  end
  local result = ('ctx %dk'):format(math.floor(ctx.used / 1000))
  return ctx.percent and (result .. (' (%d%%)'):format(ctx.percent)) or result
end)

--- `5h 57% (2h13m) · wk 12%`: rate limits of the profile's account, with the
--- time until the 5-hour window resets. Claude only.
M.limits = text(function(d)
  local parts = {}
  local five, week = d.limits.five_hour, d.limits.seven_day
  if five then
    local part = ('5h %d%%'):format(five.percent)
    table.insert(parts, five.resets_in and (part .. (' (%s)'):format(duration(five.resets_in))) or part)
  end
  if week then
    table.insert(parts, ('wk %d%%'):format(week.percent))
  end
  return table.concat(parts, ' · ')
end)

--- `ctx 20k (2%) · 5h 57% (2h13m) · wk 12%`
function M.usage()
  local parts = vim.tbl_filter(function(part)
    return part ~= ''
  end, { M.context(), M.limits() })
  return table.concat(parts, ' · ')
end

--- The session's title (`new session` before it has one).
M.title = text(function(d)
  return d.title or (d.file and vim.fn.fnamemodify(d.file, ':t:r')) or 'new session'
end)

--- The session file's name, '' before the first prompt.
M.file = text(function(d)
  return d.file and vim.fs.basename(d.file) or nil
end)

--- The folder the agent works in, with `~` for the home folder.
M.cwd = text(function(d)
  return vim.fn.fnamemodify(d.cwd, ':~')
end)

--- `{ info, usage, progress }` for three statusline sections:
---   info:     󰚩 profile · model · effort · mode · queued prompts
---   usage:    context, 5h and weekly limits
---   progress: activity, todo progress
--- Each '' when empty; all '' without a session.
function M.parts()
  local s = current()
  if not s then
    return { info = '', usage = '', progress = '' }
  end
  shared = lazy(s)
  local ok, result = pcall(M._parts)
  shared = nil
  if not ok then
    error(result, 0)
  end
  return result
end

--- M.parts() with `shared` set.
function M._parts()
  local function join(list)
    return table.concat(
      vim.tbl_filter(function(part)
        return part ~= ''
      end, list),
      ' · '
    )
  end
  local profile = M.profile()
  return {
    info = join({ profile ~= '' and ('󰚩 ' .. profile) or '', M.model(), M.effort(), M.mode(), M.queue() }),
    usage = M.usage(),
    progress = join({ M.activity(), M.todos() }),
  }
end

--- A complete statusline for chat windows, for users without their own:
--- file name, the session parts and the cursor position.
---   vim.wo.statusline = "%!v:lua.require'acp_agent.statusline'.render()"
function M.render()
  local parts = M.parts()
  local sections = vim.tbl_filter(function(part)
    return part ~= ''
  end, { parts.info, parts.usage, parts.progress })
  return ' %<%t  ' .. table.concat(sections, '  │  ') .. '%= %l:%c '
end

return M
