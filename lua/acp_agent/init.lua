-- AI agent sessions inside Neovim, over the Agent Client Protocol (ACP).
-- The command is defined in plugin/acp_agent.lua; this module loads on first use.
--
--   :AcpAgent              toggle the chat of the current tab (starts a session if needed)
--   :AcpAgent new [name]   start a session (asks which agent profile when no name given)
--   :AcpAgent send         send the prompt
--   :AcpAgent cancel       cancel the current turn
--   :AcpAgent mode|model|effort [value]   switch mode / model / effort
--   :AcpAgent config       pick any option the agent exposes
--   :AcpAgent history      pick a previous prompt
--   :AcpAgent resume       reopen a session from its transcript file
--   :AcpAgent sessions     pick one of the running sessions and show its chat
--   :AcpAgent plan         jump to the latest plan in the transcript (again: the one before)
--   :AcpAgent queue        show queued prompts in a float (d remove, <CR> edit)
--   :AcpAgent rename [name]   rename the session (title in the header; the file name follows, date prefix stays)
--   :AcpAgent add          add a reference to the current file (or selection) to the prompt
--   :AcpAgent trust|untrust   manage trusted folders
--   :AcpAgent close        stop the agent and close the chat

local config = require('acp_agent.config')
local format = require('acp_agent.format')
local session = require('acp_agent.session')
local history = require('acp_agent.history')
local trust = require('acp_agent.trust')
local picker = require('acp_agent.picker')
local session_files = require('acp_agent.session_files')
local question = require('acp_agent.question')

local M = {}
local actions = {}

local function notify(message, level)
  vim.notify('AcpAgent: ' .. message, level or vim.log.levels.WARN)
end

local function with_session(fn)
  return function(...)
    local current = session.current()
    if not current then
      return notify('no session in this tab, start one with :AcpAgent new')
    end
    return fn(current, ...)
  end
end

-- ---------------------------------------------------------------------------
-- Starting and resuming
-- ---------------------------------------------------------------------------

local function start(profile_name, opts)
  opts = opts or {}
  local profile = config.profile(profile_name)
  if not profile then
    return notify('unknown agent profile ' .. tostring(profile_name), vim.log.levels.ERROR)
  end
  -- Normalized (`..` resolved) and with symlinks resolved: trust is per
  -- folder, by name, so `trusted/../other` or a link to another folder must
  -- not count as `trusted`. The session runs in that same resolved folder.
  local cwd = vim.fs.normalize(opts.cwd or vim.fn.getcwd())
  if vim.fn.isdirectory(cwd) == 0 then
    return notify('folder does not exist: ' .. cwd, vim.log.levels.ERROR)
  end
  cwd = trust.key(cwd)
  trust.check(profile, cwd, function()
    session.start({ profile = profile_name, cwd = cwd, file = opts.file, id = opts.id, title = opts.title })
  end)
end

local function profile_label(name)
  local label = config.profile(name).label
  return (label and label ~= name) and ('%s (%s)'):format(name, label) or name
end

function actions.new(name)
  name = name or config.options.default_agent
  if name then
    return start(name)
  end
  -- Picking the profile also asks for the session's name. Empty: made from
  -- the first prompt; <Esc>: don't start.
  picker.select(config.profile_names(), {
    prompt = 'Start agent',
    kind = 'acp_agent_profile',
    format_item = profile_label,
  }, function(choice)
    if not choice then
      return
    end
    vim.ui.input({ prompt = 'Session name (empty: from the first prompt): ' }, function(title)
      if title == nil then
        return
      end
      start(choice, { title = vim.trim(title) ~= '' and title or nil })
    end)
  end)
end

--- Header fields of a session file, nil for anything that isn't one.
local read_frontmatter = session_files.read_header

local function resume_file(file)
  local existing = session.find_by_file(file)
  if existing then
    session.focus(existing)
    if existing.status == 'error' then
      existing:connect()
    end
    return
  end
  local fields = read_frontmatter(file)
  if not fields then
    return notify('not a session file: ' .. file, vim.log.levels.ERROR)
  end
  -- The header is text in a file anyone could have written. The id is passed
  -- to the agent: only plain id characters (an id like
  -- `--dangerously-skip-permissions` would be a flag on a command line).
  if not fields.session_id:match('^%w[%w_.:-]*$') then
    return notify('invalid session_id in ' .. file, vim.log.levels.ERROR)
  end
  if not (fields.cwd and vim.startswith(fields.cwd, '/')) then
    return notify('invalid cwd in ' .. file, vim.log.levels.ERROR)
  end
  start(fields.agent, { cwd = fields.cwd, file = file, id = fields.session_id })
end

--- The name part of a session file name, readable: `2026-11-30-1425-fix-it.org`
--- → `fix it`. The title of older files that have no `title` field.
local function title_from_file(file)
  return (vim.fs.basename(file):gsub('^%d+%-%d+%-%d+%-%d+%-', ''):gsub('%.%w+$', ''):gsub('%-', ' '))
end

-- Titles longer than this are cut in the pickers, so the next column stays close.
local picker_title_width = 50

local function picker_title(title)
  if vim.fn.strchars(title) > picker_title_width then
    return vim.fn.strcharpart(title, 0, picker_title_width - 1) .. '…'
  end
  return title
end

--- Picker lines from rows of columns, every column but the last padded to its
--- widest cell, separated by two spaces.
local function align(rows)
  local widths = {}
  for _, row in ipairs(rows) do
    for i = 1, #row - 1 do
      widths[i] = math.max(widths[i] or 0, vim.fn.strdisplaywidth(row[i]))
    end
  end
  local lines = {}
  for index, row in ipairs(rows) do
    local cells = {}
    for i, cell in ipairs(row) do
      cells[i] = i < #row and (cell .. string.rep(' ', widths[i] - vim.fn.strdisplaywidth(cell))) or cell
    end
    -- No trailing spaces when the last cells are empty (no file yet).
    lines[index] = (table.concat(cells, '  '):gsub('%s+$', ''))
  end
  return lines
end

---@class agent.ResumeItem
---@field file string Full path of the transcript
---@field name string File name
---@field agent string Profile name from the frontmatter
---@field label string Profile label (personal, work, ...)
---@field workdir? string Project folder of the session (not `cwd`: Snacks would prefix `file` with it)
---@field created? string
---@field title string Session title (from the file name for older files)
---@field text string Display text: `<label>  <title>  <file name>`

--- Session files of every profile, newest first, as picker items. Only those
--- `keep(fields)` accepts (default: the ones not archived).
---@param keep? fun(fields: table): boolean
local function resume_items(keep)
  keep = keep or function(fields)
    return not session_files.is_archived(fields)
  end
  local items = {}
  for _, entry in ipairs(session_files.list()) do
    local fields = entry.fields
    if keep(fields) then
      local agent_profile = config.profile(fields.agent)
      table.insert(items, {
        file = entry.file,
        name = vim.fs.basename(entry.file),
        agent = fields.agent,
        label = agent_profile and agent_profile.label or fields.agent or '?',
        workdir = fields.cwd,
        created = fields.created,
        title = (fields.title and fields.title ~= '') and fields.title or title_from_file(entry.file),
      })
    end
  end
  local rows = {}
  for index, item in ipairs(items) do
    rows[index] = { item.label, picker_title(item.title), item.name }
  end
  for index, line in ipairs(align(rows)) do
    items[index].text = line
  end
  return items
end

--- `:AcpAgent resume [archived]`: resume the session file in the current
--- buffer, else one from a picker. `archived`: always the picker, of the
--- archived sessions only; resuming one keeps it archived.
function actions.resume(arg)
  local archived = arg == 'archived'
  if arg and not archived then
    return notify('unknown argument ' .. arg .. " (only 'archived')", vim.log.levels.ERROR)
  end
  -- Resume the session file in the current buffer, if it is one.
  local current_file = vim.api.nvim_buf_get_name(0)
  if not archived and current_file ~= '' and read_frontmatter(current_file) then
    return resume_file(current_file)
  end

  local items = resume_items(archived and session_files.is_archived or nil)
  if #items == 0 then
    return notify(archived and 'no archived sessions' or 'no sessions to resume', vim.log.levels.INFO)
  end

  picker.select(items, {
    prompt = archived and 'Resume archived session' or 'Resume session',
    kind = 'acp_agent_resume',
    preview = function(item)
      return { file = item.file }
    end,
  }, function(item)
    if item then
      resume_file(item.file)
    end
  end)
end

---@class agent.SessionItem
---@field key integer Session key (not the session: Snacks deep-copies items)
---@field buf integer Transcript buffer (Snacks previews it)
---@field file? string Session file, nil before the first prompt
---@field text string Display text: `<label>  <title>  <status>  <file name>`

--- Pick one of the running sessions and show its chat.
function actions.sessions()
  local list = session.list()
  if #list == 0 then
    return notify('no sessions, start one with :AcpAgent new', vim.log.levels.INFO)
  end
  local current = session.current()
  -- Columns: profile label, title (● marks the current session), status, file name.
  local items, rows = {}, {}
  for index, s in ipairs(list) do
    local file = s.chat:has_file() and vim.api.nvim_buf_get_name(s.chat.buf) or nil
    local title = s.chat:title() or (file and title_from_file(file)) or 'new session'
    rows[index] = {
      s.profile and s.profile.label or s.profile_name,
      (s == current and '● ' or '') .. picker_title(title),
      s:activity() or (s.status == 'error' and 'Stopped' or 'Idle'),
      file and vim.fs.basename(file) or '',
    }
    items[index] = { key = s.key, buf = s.chat.buf, file = file }
  end
  for index, line in ipairs(align(rows)) do
    items[index].text = line
  end

  picker.select(items, {
    prompt = 'Agent sessions',
    kind = 'acp_agent_sessions',
    preview = function(item)
      return { file = item.file, buf = item.buf }
    end,
  }, function(item)
    local chosen = item and session.get(item.key)
    if chosen then
      session.focus(chosen)
    end
  end)
end

actions.plan = with_session(function(s)
  if not s.chat:jump_to_plan() then
    notify('no plan in this session yet', vim.log.levels.INFO)
  end
end)

function actions.toggle()
  local current = session.current()
  if current then
    current.chat:toggle()
  else
    actions.new()
  end
end

-- ---------------------------------------------------------------------------
-- Session actions
-- ---------------------------------------------------------------------------

actions.send = with_session(function(s)
  s:send(s.chat:take_prompt())
end)

actions.cancel = with_session(function(s)
  s:cancel()
end)

actions.queue = with_session(function(s)
  require('acp_agent.queue').open(s)
end)

actions.rename = with_session(function(s, name)
  local function apply(text)
    if not text or vim.trim(text) == '' then
      return
    end
    local ok, message = s.chat:rename(text)
    if message then
      notify(message, ok and vim.log.levels.INFO or vim.log.levels.ERROR)
    end
  end
  if name then
    return apply(name)
  end
  -- The current title; older files without one offer the name from the file.
  local current = s.chat:title() or (s.chat:has_file() and title_from_file(vim.api.nvim_buf_get_name(s.chat.buf))) or ''
  vim.ui.input({ prompt = 'Rename session: ', default = current }, apply)
end)

actions.close = with_session(function(s)
  s:close()
end)

actions.history = with_session(function(s)
  picker.select(history.list(), {
    prompt = 'Prompt history',
    kind = 'acp_agent_history',
    format_item = function(text)
      return (text:gsub('\n', ' ⏎ '))
    end,
  }, function(text)
    if text then
      s.chat:open()
      s.chat:set_prompt(text)
    end
  end)
end)

--- Add `@file` (or `@file#L10-20` for a range) to the prompt.
actions.add = with_session(function(s, _, range)
  local path = vim.api.nvim_buf_get_name(0)
  if path == '' or vim.b.agent_session then
    return notify('current buffer is not a file')
  end
  local ref = '@' .. (vim.fs.relpath(s.cwd, path) or path)
  if range then
    ref = ref .. ('#L%d-%d'):format(range[1], range[2])
  end
  local prompt = s.chat:get_prompt()
  s.chat:open()
  s.chat:set_prompt((vim.trim(prompt) == '' and '' or prompt .. ' ') .. ref .. ' ')
  vim.cmd.startinsert({ bang = true })
end)

--- Trust the current folder: the same question as before a session, with
--- the project's Claude config to read, so it is never trusted unseen.
function actions.trust()
  local dir = trust.key(vim.fn.getcwd())
  trust.check({}, dir, function()
    vim.notify('AcpAgent: trusted ' .. dir)
  end)
end

function actions.untrust()
  local dir = trust.key(vim.fn.getcwd())
  if trust.remove(dir) then
    return vim.notify('AcpAgent: removed ' .. dir .. ' from trusted folders')
  end
  local covering = trust.covering(dir)
  if covering then
    return notify(('%s is trusted through %s: run :AcpAgent untrust there'):format(dir, covering))
  end
  notify(dir .. ' is not trusted', vim.log.levels.INFO)
end

-- ---------------------------------------------------------------------------
-- Archiving and deleting sessions (see session_files.lua)
-- ---------------------------------------------------------------------------

--- The session the current window is about: the chat of the current buffer
--- or tab, or the session file in the current buffer. Returns its file (nil
--- before the first prompt) and its running session (if any); nil, nil
--- when there is none.
---@return string? file, agent.Session? running
local function current_target()
  local running = session.get(vim.b.agent_session or vim.t.agent_session)
  if running then
    return running.chat:has_file() and vim.api.nvim_buf_get_name(running.chat.buf) or nil, running
  end
  local file = vim.api.nvim_buf_get_name(0)
  if file ~= '' and session_files.read_header(file) then
    return file, session.find_by_file(file)
  end
end

--- Call `fn(file, running)` for the session an action is about: the one
--- named by `name` (a completion from session_files.name()), else the
--- current one, else one picked among the sessions `keep` accepts.
local function with_target(name, keep, prompt, fn)
  if name then
    local file, err = session_files.find(name)
    if not file then
      return notify(err, vim.log.levels.ERROR)
    end
    return fn(file, session.find_by_file(file))
  end
  local file, running = current_target()
  if running and not file then
    return notify('this session has no file yet (it is written on the first prompt)')
  end
  if file then
    return fn(file, running)
  end
  local items = resume_items(keep)
  if #items == 0 then
    return notify('no sessions to choose from', vim.log.levels.INFO)
  end
  picker.select(items, {
    prompt = prompt,
    kind = 'acp_agent_resume',
    preview = function(item)
      return { file = item.file }
    end,
  }, function(item)
    if item then
      fn(item.file, session.find_by_file(item.file))
    end
  end)
end

local function title_of(file)
  local fields = session_files.read_header(file) or {}
  return (fields.title and fields.title ~= '') and fields.title or title_from_file(file)
end

--- Archive every session not changed for `days` days, after one question.
local function archive_older(days)
  local items = session_files.older_than(days)
  if #items == 0 then
    return notify(('no sessions without activity for %d days'):format(days), vim.log.levels.INFO)
  end
  local context = { ('%d sessions without activity for %d days:'):format(#items, days), '' }
  for _, item in ipairs(items) do
    table.insert(context, '- ' .. title_of(item.file) .. '  (' .. item.name .. ')')
  end
  question.ask({
    title = 'Archive old sessions?',
    context = context,
    filetype = 'markdown',
    options = { { label = ('Archive %d sessions'):format(#items), icon = '✓' }, { label = 'Cancel', icon = '✗' } },
    cancel_index = 2,
  }, function(result)
    if not (result and result.index == 1) then
      return
    end
    for _, item in ipairs(items) do
      session_files.archive(item.file)
    end
    notify(('archived %d sessions'):format(#items), vim.log.levels.INFO)
  end)
end

--- `:AcpAgent archive [name | older <days>d]`: hide a session from the
--- resume picker (a header field, the file stays where it is).
function actions.archive(arg)
  local days = arg and arg:match('^older%s+(%d+)d?$')
  if days then
    return archive_older(tonumber(days))
  end
  with_target(
    arg,
    function(fields)
      return not session_files.is_archived(fields)
    end,
    'Archive session',
    function(file)
      if session_files.is_archived(session_files.read_header(file)) then
        return notify(title_of(file) .. ' is archived already', vim.log.levels.INFO)
      end
      session_files.archive(file)
      notify(('archived "%s" (:AcpAgent unarchive brings it back)'):format(title_of(file)), vim.log.levels.INFO)
    end
  )
end

--- `:AcpAgent unarchive [name]`: show an archived session in the resume picker again.
function actions.unarchive(arg)
  with_target(arg, session_files.is_archived, 'Unarchive session', function(file)
    if not session_files.is_archived(session_files.read_header(file)) then
      return notify(title_of(file) .. ' is not archived', vim.log.levels.INFO)
    end
    session_files.unarchive(file)
    notify(('unarchived "%s"'):format(title_of(file)), vim.log.levels.INFO)
  end)
end

--- `:AcpAgent delete [name]`: delete a session file after a question, and
--- Claude's own copy of the session per `delete_claude_session`. A session
--- that is working or waiting for an answer is never deleted; an idle one is
--- closed first.
function actions.delete(arg)
  with_target(
    arg,
    function()
      return true
    end,
    'Delete session',
    function(file, running)
      if running and (running.status == 'running' or running.status == 'starting' or running.waiting) then
        return notify('the session is working: cancel it first (:AcpAgent cancel)')
      end
      local fields = session_files.read_header(file) or {}
      local claude = session_files.claude_files(config.profile(fields.agent or ''), fields.session_id)
      local setting = config.options.delete_claude_session
      local context = { title_of(file), '', file }
      -- `picks[i]`: whether choice i also removes Claude's copy (nil: cancel).
      local options, picks
      if #claude == 0 or setting == false then
        options, picks = { { label = 'Delete', icon = '✓' } }, { false }
        if #claude > 0 then
          vim.list_extend(context, { '', "Claude's own copy is kept (delete_claude_session = false)." })
        end
      elseif setting == true then
        options, picks = { { label = "Delete, with Claude's copy", icon = '✓' } }, { true }
      else
        options = {
          { label = "Delete, with Claude's copy", icon = '✓✓' },
          { label = 'Delete the transcript only', icon = '✓' },
        }
        picks = { true, false }
      end
      if #claude > 0 and setting ~= false then
        vim.list_extend(context, { '', "Claude's own copy of the session (`claude --resume` reads it):" })
        vim.list_extend(context, claude)
      end
      table.insert(options, { label = 'Cancel', icon = '✗' })
      question.ask({
        title = 'Delete session?',
        context = context,
        options = options,
        cancel_index = #options,
      }, function(result)
        local also_claude = result and picks[result.index]
        if also_claude == nil then
          return
        end
        if running then
          local prompt_buf = running.chat.prompt_buf
          running:close()
          pcall(vim.api.nvim_buf_delete, prompt_buf, { force = true })
        end
        local failed = session_files.delete(file, also_claude)
        if #failed > 0 then
          return notify('could not remove: ' .. table.concat(failed, ', '), vim.log.levels.ERROR)
        end
        notify(('deleted "%s"%s'):format(context[1], also_claude and " and Claude's copy" or ''), vim.log.levels.INFO)
      end)
    end
  )
end

-- ---------------------------------------------------------------------------
-- Config options (mode, model, effort, ...)
-- ---------------------------------------------------------------------------

--- Option values, with grouped values flattened.
local function option_values(option)
  local values = {}
  for _, item in ipairs(option.options or {}) do
    if item.options then
      vim.list_extend(values, item.options)
    else
      table.insert(values, item)
    end
  end
  return values
end

local function choose_option(s, name, value)
  local option = s:config_option(name)
  if not option then
    return notify(('%s does not support %s'):format(s.profile_name, name))
  end
  if value then
    return s:set_config(option, value)
  end
  picker.select(option_values(option), {
    prompt = option.name,
    kind = 'acp_agent_option',
    format_item = function(item)
      local current = item.value == option.currentValue and '● ' or '  '
      return current .. (item.name or item.value) .. (item.description and (' — ' .. item.description) or '')
    end,
  }, function(item)
    if item then
      s:set_config(option, item.value)
    end
  end)
end

actions.mode = with_session(function(s, value)
  choose_option(s, 'mode', value)
end)

actions.model = with_session(function(s, value)
  choose_option(s, 'model', value)
end)

actions.effort = with_session(function(s, value)
  choose_option(s, 'thought_level', value)
end)

actions.config = with_session(function(s)
  picker.select(s.config_options, {
    prompt = 'Agent option',
    kind = 'acp_agent_options',
    format_item = function(option)
      return ('%s: %s'):format(option.name, option.currentValue)
    end,
  }, function(option)
    if option then
      choose_option(s, option.id)
    end
  end)
end)

-- ---------------------------------------------------------------------------
-- Command, keymaps, statusline, completion
-- ---------------------------------------------------------------------------

local option_for_action = { mode = 'mode', model = 'model', effort = 'thought_level' }

local function complete(arglead, cmdline)
  local args = vim.split(cmdline, '%s+', { trimempty = true })
  local completing_action = #args == 1 or (#args == 2 and arglead ~= '')
  local candidates = {}
  if completing_action then
    candidates = vim.tbl_keys(actions)
  elseif args[2] == 'new' then
    candidates = config.profile_names()
  elseif args[2] == 'resume' and (#args == 2 or (#args == 3 and arglead ~= '')) then
    candidates = { 'archived' }
  elseif
    (args[2] == 'archive' or args[2] == 'unarchive' or args[2] == 'delete')
    and (#args == 2 or (#args == 3 and arglead ~= ''))
  then
    -- Session names: not archived ones to archive, archived ones to unarchive.
    for _, item in ipairs(session_files.list()) do
      local archived = session_files.is_archived(item.fields)
      if args[2] == 'delete' or (args[2] == 'archive') ~= archived then
        table.insert(candidates, item.name)
      end
    end
    if args[2] == 'archive' then
      table.insert(candidates, 'older')
    end
  elseif option_for_action[args[2]] and session.current() then
    local option = session.current():config_option(option_for_action[args[2]])
    candidates = option and vim.tbl_map(function(item)
      return item.value
    end, option_values(option)) or {}
  end
  table.sort(candidates)
  return vim.tbl_filter(function(candidate)
    return vim.startswith(candidate, arglead)
  end, candidates)
end

--- Run `:AcpAgent [action] [arg]` (see plugin/acp_agent.lua).
function M.command(cmd)
  local name = cmd.fargs[1] or 'toggle'
  local action = actions[name]
  if not action then
    return notify('unknown action ' .. name, vim.log.levels.ERROR)
  end
  -- Everything after the action is one argument, so `:AcpAgent rename two words` works.
  local arg = #cmd.fargs > 1 and table.concat(cmd.fargs, ' ', 2) or nil
  action(arg, cmd.range > 0 and { cmd.line1, cmd.line2 } or nil)
end

M.complete = complete

--- Names of the :AcpAgent actions.
function M.actions()
  local names = vim.tbl_keys(actions)
  table.sort(names)
  return names
end

--- The statusline in three parts for separate sections (`%` escaped):
--- `{ info, usage, progress }`, each '' when empty. All '' without a session.
--- More helpers: lua/acp_agent/statusline.lua.
function M.statusline_parts()
  return require('acp_agent.statusline').parts()
end

--- Winbar of a transcript window: the session file name.
function M.winbar()
  local name = vim.fn.expand('%:t')
  if name == '' then
    name = 'new session'
  end
  return ' ' .. name:gsub('%%', '%%%%')
end

--- Folder the current session works in, or nil without a session.
function M.session_cwd()
  local current = session.current()
  return current and current.cwd
end

--- A ready-made statusline for chat windows (see statusline.lua `render()`).
function M.statusline()
  return require('acp_agent.statusline').render()
end

--- Optional: the defaults work without it. Can be called again to change options.
---@param opts? table See lua/acp_agent/config.lua for every option.
function M.setup(opts)
  config.setup(opts)
  require('acp_agent.keymaps').create()
end

-- Once, on the first use of the plugin.
require('acp_agent.notify').setup()
vim.api.nvim_create_autocmd('VimLeavePre', {
  group = vim.api.nvim_create_augroup('acp_agent', { clear = true }),
  callback = session.stop_all,
})

return M
