-- A single agent session: the agent process (ACP client), its state and its chat UI.

local Client = require('acp_agent.acp')
local Chat = require('acp_agent.chat')
local config = require('acp_agent.config')
local envgrant = require('acp_agent.envgrant')
-- vim.uri on Neovim 0.14, the deprecated vim.uri_* functions before it.
local uri_from_fname = require('vim.uri').from_fname or vim.uri_from_fname
local format = require('acp_agent.format')
local header = require('acp_agent.header')
local history = require('acp_agent.history')
local permission = require('acp_agent.permission')
local question = require('acp_agent.question')
local usage_store = require('acp_agent.usage')

local M = {}

---@type table<integer, agent.Session>
local sessions = {}
local next_key = 1
local last_key = nil

-- Lines of the agent's stderr kept for the error message when it exits.
local stderr_tail_lines = 10

---@class agent.Session
local Session = {}
Session.__index = Session

-- ---------------------------------------------------------------------------
-- Registry
-- ---------------------------------------------------------------------------

--- Session of the current buffer (transcript or prompt), else the one shown
--- in the current tab, else the last one used. While a statusline is drawn,
--- the "current" buffer is the one of the window being drawn.
function M.current()
  return sessions[vim.b.agent_session or 0] or sessions[vim.t.agent_session or 0] or sessions[last_key or 0]
end

--- All sessions, the last used first, then newest first.
---@return agent.Session[]
function M.list()
  local list = vim.tbl_values(sessions)
  table.sort(list, function(a, b)
    if (a.key == last_key) ~= (b.key == last_key) then
      return a.key == last_key
    end
    return a.key > b.key
  end)
  return list
end

--- Make `session` the last used one and show its chat.
function M.focus(session)
  last_key = session.key
  session.chat:open()
end

function M.get(key)
  return sessions[key]
end

function M.find_by_file(file)
  for _, session in pairs(sessions) do
    if vim.api.nvim_buf_get_name(session.chat.buf) == file then
      return session
    end
  end
end

--- Stop all agent processes (on Neovim exit).
function M.stop_all()
  usage_store.flush()
  for _, session in pairs(sessions) do
    envgrant.clear(session)
    if session.client then
      session.client:stop()
    end
  end
end

---@param opts { profile: string, cwd: string, file?: string, id?: string, title?: string }
function M.start(opts)
  -- Granted values left on disk by a Neovim that was killed (once per Neovim).
  pcall(envgrant.clean_stale)
  local self = setmetatable({
    key = next_key,
    profile_name = opts.profile,
    profile = config.profile(opts.profile),
    cwd = opts.cwd,
    id = opts.id,
    status = 'starting', -- starting | idle | running | error
    waiting = false, -- a question is waiting for the user
    queue = {},
    tool_calls = {},
    config_options = {},
    commands = {},
    -- The agent's text since the prompt or the last plan approval: the plan
    -- when the agent writes it as a reply instead of passing it (see permission.lua).
    reply_text = {},
    -- The latest plan (markdown), shown again when an approval comes without one.
    last_plan = nil,
  }, Session)
  next_key = next_key + 1
  sessions[self.key] = self

  -- A resumed session shows its last known context usage right away.
  self.usage = usage_store.session(opts.id)

  self.format = format.for_file(opts.file) or format.for_profile(opts.profile)
  self.chat = Chat.new(self, opts.file)
  if not opts.file and opts.title then
    -- The session's name, given when it started: used for the file on the first prompt.
    self.chat:rename(opts.title)
  end
  self.turns = self.chat:count_turns()
  M.focus(self)
  require('acp_agent.notify').event('AcpAgentSessionStart', {
    session = self.key,
    profile = self.profile_name,
    cwd = self.cwd,
    file = opts.file,
  })
  self:connect()
  return self
end

-- ---------------------------------------------------------------------------
-- Connection
-- ---------------------------------------------------------------------------

function Session:mcp_servers(capabilities)
  local http = capabilities.mcpCapabilities and capabilities.mcpCapabilities.http
  if not http then
    return {}
  end
  local server = require('acp_agent.mcp.server')
  return {
    {
      type = 'http',
      name = 'nvim',
      url = server.url(self.key),
      headers = { { name = 'Authorization', value = 'Bearer ' .. server.token(self.key) } },
    },
  }
end

--- Spawn the agent and create (or reattach to) the ACP session.
function Session:connect()
  self.status = 'starting'
  self.stderr_tail = {}
  self:redraw()

  local client, err = Client.new({
    cmd = self.profile.cmd,
    cwd = self.cwd,
    env = config.agent_env(self.profile),
    on_notification = function(method, params)
      if method == 'session/update' then
        self:handle_update(params.update or {})
      end
    end,
    on_request = function(method, params, respond)
      self:handle_request(method, params, respond)
    end,
    on_stderr = function(data)
      -- Debug output; problems worth showing come as notices in the transcript.
      -- The last lines are kept: they say why, when the agent exits.
      for line in data:gmatch('[^\r\n]+') do
        table.insert(self.stderr_tail, line)
      end
      while #self.stderr_tail > stderr_tail_lines do
        table.remove(self.stderr_tail, 1)
      end
    end,
    on_exit = function(code)
      local message = ('agent exited with code %s'):format(code)
      if #self.stderr_tail > 0 then
        message = ('%s. Its last output:\n%s'):format(message, table.concat(self.stderr_tail, '\n'))
      end
      self:fail(message)
    end,
  })
  if not client then
    return self:fail(err)
  end
  self.client = client

  client:request('initialize', {
    protocolVersion = 1,
    clientCapabilities = { fs = { readTextFile = false, writeTextFile = false }, terminal = false },
    clientInfo = { name = 'neovim', version = tostring(vim.version()) },
  }, function(init_err, init)
    if init_err then
      return self:fail('initialize failed: ' .. (init_err.message or vim.inspect(init_err)))
    end
    local capabilities = init.agentCapabilities or {}
    local params = {
      cwd = self.cwd,
      mcpServers = self:mcp_servers(capabilities),
      _meta = self.profile.session_meta,
    }

    local method = 'session/new'
    if self.id then
      -- Reattach. session/load replays history, which lets us pick up turns
      -- made outside of Neovim (e.g. in the native CLI).
      params.sessionId = self.id
      method = capabilities.loadSession and 'session/load' or 'session/resume'
      self.replay = method == 'session/load' and {} or nil
    end

    client:request(method, params, function(session_err, result)
      if session_err then
        return self:fail(('%s failed: %s'):format(method, session_err.message or vim.inspect(session_err)))
      end
      result = result or {}
      self.id = self.id or result.sessionId
      self:set_config_options(result)
      if self.replay then
        self:apply_replay(self.replay)
        self.replay = nil
      end
      self.status = 'idle'
      self:redraw()
      self:next_in_queue()
    end)
  end)
end

function Session:fail(message)
  self.status = 'error'
  self.waiting = false
  envgrant.clear(self)
  -- Commands and files allowed for the session (permission.lua,
  -- mcp/tools.lua) end with it.
  self.command_grants = nil
  self.file_grants = nil
  question.cancel(self.key)
  self.chat:stop_spinner()
  vim.notify('AcpAgent: ' .. message, vim.log.levels.ERROR)
  self:redraw()
end

--- Stop the agent process (the session itself stays on disk and can be resumed).
function Session:disconnect()
  self:cancel()
  envgrant.clear(self)
  -- Commands and files allowed for the session (permission.lua,
  -- mcp/tools.lua) end with it.
  self.command_grants = nil
  self.file_grants = nil
  if self.client then
    self.client:stop()
    self.client = nil
  end
  self.status = 'error'
  self.chat:stop_spinner()
end

function Session:close()
  self:disconnect()
  self.chat:save()
  self.chat:close()
  sessions[self.key] = nil
  -- Its MCP token stops working (only when the server was ever started).
  if package.loaded['acp_agent.mcp.server'] then
    require('acp_agent.mcp.server').revoke(self.key)
  end
  if last_key == self.key then
    last_key = nil
  end
  self:redraw()
end

-- ---------------------------------------------------------------------------
-- Prompts
-- ---------------------------------------------------------------------------

function Session:send(text)
  if text == '' then
    return
  end
  history.add(text)
  if self.status ~= 'idle' then
    table.insert(self.queue, text)
    vim.notify(('AcpAgent: prompt queued (%d waiting)'):format(#self.queue))
    self:queue_changed()
  else
    self:run_turn(text)
  end
  -- Scroll to the end, where the new prompt is (or will be, once a queued one
  -- runs), and follow it from now on, also if the user had scrolled away.
  self.chat:show_end()
end

function Session:next_in_queue()
  local text = table.remove(self.queue, 1)
  if text then
    self:queue_changed()
    self:run_turn(text)
  end
end

--- Call after any change to `self.queue`: updates the queue float and the statusline.
function Session:queue_changed()
  require('acp_agent.queue').refresh(self)
  self:redraw()
end

--- `@path` mentions of existing files are sent as resource links too.
local function prompt_blocks(text, cwd)
  local blocks = { { type = 'text', text = text } }
  for mention in text:gmatch('@([^%s]+)') do
    local path = vim.fs.normalize(vim.fs.joinpath(cwd, (mention:gsub('#.*$', ''))))
    if vim.fn.filereadable(path) == 1 then
      table.insert(blocks, { type = 'resource_link', name = mention, uri = uri_from_fname(path) })
    end
  end
  return blocks
end

--- Set the number of prompts in the transcript, also in the file header:
--- resuming reads it to find the turns the transcript doesn't have.
function Session:set_turns(turns)
  self.turns = turns
  if self.chat:has_file() and self.chat:frontmatter_end() > 0 then
    self.chat:set_metadata('turns', turns)
  end
end

function Session:run_turn(text)
  if not self.chat:has_file() then
    self.chat:create_file(text, {
      { 'agent', self.profile_name },
      { 'session_id', self.id },
      { 'cwd', self.cwd },
      { 'created', os.date('%Y-%m-%dT%H:%M:%S') },
      { 'turns', self.turns },
    })
  end

  self.reply_text = {}
  local time = self.format.now()
  self.chat:append_block(('%s\n\n%s'):format(self.format.heading(header.text(self, 'user', time)), text))
  self.chat:append_block(self.format.heading(header.text(self, 'agent', time)))
  self:set_turns(self.turns + 1)
  self.status = 'running'
  self.chat:start_spinner()
  self:redraw()

  self.client:request('session/prompt', {
    sessionId = self.id,
    prompt = prompt_blocks(text, self.cwd),
  }, function(err, result)
    if self.status == 'error' then
      return
    end
    self.status = 'idle'
    self.current_tool = nil
    -- Environment granted for this turn (request_env) is taken back.
    envgrant.end_turn(self)
    self.chat:stop_spinner()
    -- Close what the streamed text left open (an org code block or quote).
    self.chat:finish_stream()
    if err then
      self.chat:append_block(self.format.aside(('error: %s'):format(err.message or vim.inspect(err))))
    elseif result and result.stopReason ~= 'end_turn' then
      self.chat:append_block(self.format.aside(result.stopReason))
    end
    self.chat:save()
    usage_store.flush()
    self:redraw()
    require('acp_agent.notify').event('AcpAgentTurnEnd', {
      session = self.key,
      profile = self.profile_name,
      stop_reason = result and result.stopReason,
      error = err and (err.message or 'unknown'),
      queued = #self.queue,
    })
    if #self.queue == 0 and not (result and result.stopReason == 'cancelled') then
      require('acp_agent.notify').send(
        'turn_end',
        ('%s finished'):format(require('acp_agent.notify').profile_title(self.profile_name)),
        err and ('Error: %s'):format(err.message or 'unknown') or vim.fs.basename(self.cwd)
      )
    end
    self:next_in_queue()
  end)
end

function Session:cancel()
  self.queue = {}
  self:queue_changed()
  question.cancel(self.key)
  if self.client and self.status == 'running' then
    self.client:notify('session/cancel', { sessionId = self.id })
  end
end

-- ---------------------------------------------------------------------------
-- Messages from the agent
-- ---------------------------------------------------------------------------

function Session:handle_update(update)
  local kind = update.sessionUpdate

  -- Tool calls arrive as a call plus updates, which often leave out the title
  -- and kind: keep those per call (not its input or content: an edit holds
  -- the whole old and new file).
  local call = nil
  if kind == 'tool_call' or kind == 'tool_call_update' then
    local known = self.tool_calls[update.toolCallId] or {}
    call = { title = update.title or known.title, kind = update.kind or known.kind }
    self.tool_calls[update.toolCallId] = call
  end

  if self.replay then
    -- Collect the replayed conversation, see Session:apply_replay()
    if kind == 'user_message_chunk' or kind == 'agent_message_chunk' then
      table.insert(self.replay, { role = kind == 'user_message_chunk' and 'user' or 'agent', content = update.content })
    end
    return
  end

  if kind == 'agent_message_chunk' then
    if self.new_paragraph then
      self.chat:append_block()
      self.new_paragraph = false
    end
    if update.content and update.content.type == 'text' then
      self.chat:append_text(update.content.text)
      table.insert(self.reply_text, update.content.text)
    end
  elseif kind == 'tool_call' then
    self.current_tool = update.title
    -- Text after a tool call starts a new paragraph instead of gluing to the previous sentence.
    self.new_paragraph = true
  elseif kind == 'tool_call_update' then
    self.current_tool = call.title
    if update.status == 'completed' or update.status == 'failed' then
      self.current_tool = nil
      if call.kind == 'edit' or call.kind == 'delete' or call.kind == 'move' then
        vim.cmd.checktime()
      end
    end
  elseif kind == 'plan' then
    self.plan = update.entries
  elseif kind == 'current_mode_update' then
    self:set_current_value('mode', update.currentModeId)
  elseif kind == 'config_option_update' then
    self.config_options = update.configOptions or self.config_options
  elseif kind == 'available_commands_update' then
    self.commands = update.availableCommands or {}
  elseif kind == 'usage_update' then
    self.usage = update
    usage_store.set_session(self.id, update.used, update.size)
    local rate_limit = update._meta and update._meta['_claude/rateLimit']
    if rate_limit then
      local windows = rate_limit.unifiedWindows
      if not windows and rate_limit.rateLimitType then
        windows = { [rate_limit.rateLimitType] = rate_limit }
      end
      -- Limits belong to the account, so they are shared by sessions of the profile.
      usage_store.set_rate_limits(self.profile_name, windows or {})
    end
  end

  self:request_redraw()
end

-- Updates come per streamed chunk, often hundreds a second; the spinner and
-- statusline only need to catch up with them this often.
local redraw_ms = 50

--- Refresh the spinner and the statusline soon, at most once per `redraw_ms`.
function Session:request_redraw()
  if self.redraw_scheduled then
    return
  end
  self.redraw_scheduled = true
  vim.defer_fn(function()
    self.redraw_scheduled = false
    if vim.api.nvim_buf_is_valid(self.chat.buf) then
      self.chat:update_spinner()
    end
    self:redraw()
  end, redraw_ms)
end

function Session:handle_request(method, params, respond)
  if method == 'session/request_permission' then
    permission.ask(self, params, respond)
  else
    respond(nil, { code = -32601, message = 'Method not supported by Neovim client: ' .. method })
  end
end

--- Append turns from the replayed history that the transcript doesn't have yet.
function Session:apply_replay(messages)
  -- Merge consecutive chunks of the same role into one message. The chunks
  -- are collected and joined once: appending to a string copies it, which
  -- was quadratic in the length of a long reply streamed in many chunks.
  local merged = {}
  for _, message in ipairs(messages) do
    local text = message.content and message.content.type == 'text' and message.content.text or ''
    local last = merged[#merged]
    if last and last.role == message.role then
      table.insert(last.parts, text)
    else
      table.insert(merged, { role = message.role, parts = { text } })
    end
  end
  for _, message in ipairs(merged) do
    message.text = table.concat(message.parts)
  end

  local user_turns = 0
  for _, message in ipairs(merged) do
    if message.role == 'user' then
      user_turns = user_turns + 1
    end
    if user_turns > self.turns and vim.trim(message.text) ~= '' then
      if message.role == 'user' then
        self.chat:append_block(self.format.heading('You (native)') .. '\n\n' .. vim.trim(message.text))
      else
        local reply = table.concat(self.format.convert(vim.trim(message.text)), '\n')
        self.chat:append_block(self.format.heading(self.profile.title .. ' (native)') .. '\n\n' .. reply)
      end
    end
  end
  if user_turns > self.turns then
    self:set_turns(user_turns)
  end
  self.chat:save()
end

function Session:set_waiting(waiting)
  self.waiting = waiting
  self.chat:update_spinner()
  self:redraw()
end

--- Short description of what the agent is doing, nil when idle.
--- Short status word for the spinner and the statusline. Never any tool
--- details, so nothing after it jumps around.
function Session:activity()
  if self.waiting then
    return 'Waiting for you'
  elseif self.status == 'starting' then
    return 'Starting'
  elseif self.status == 'running' then
    return 'Working'
  end
end

function Session:redraw()
  vim.api.nvim__redraw({ statusline = true })
end

-- ---------------------------------------------------------------------------
-- Config options (mode, model, effort...)
-- ---------------------------------------------------------------------------

--- Agents expose either `configOptions` or the older `modes`/`models` fields.
--- Older fields are converted to config options so the rest of the code only
--- deals with one shape.
function Session:set_config_options(result)
  if result.configOptions then
    self.config_options = result.configOptions
    return
  end
  local options = {}
  if result.modes then
    table.insert(options, {
      id = 'mode',
      category = 'mode',
      name = 'Mode',
      currentValue = result.modes.currentModeId,
      set_method = 'session/set_mode',
      options = vim.tbl_map(function(mode)
        return { value = mode.id, name = mode.name, description = mode.description }
      end, result.modes.availableModes or {}),
    })
  end
  if result.models then
    table.insert(options, {
      id = 'model',
      category = 'model',
      name = 'Model',
      currentValue = result.models.currentModelId,
      set_method = 'session/set_model',
      options = vim.tbl_map(function(model)
        return { value = model.modelId, name = model.name, description = model.description }
      end, result.models.availableModels or {}),
    })
  end
  self.config_options = options
end

--- Find an option by category ('mode', 'model', 'thought_level') or id ('effort').
function Session:config_option(name)
  for _, option in ipairs(self.config_options) do
    if option.category == name or option.id == name then
      return option
    end
  end
end

function Session:set_current_value(name, value)
  local option = self:config_option(name)
  if option then
    option.currentValue = value
  end
end

function Session:set_config(option, value)
  local params = { sessionId = self.id }
  local method = option.set_method or 'session/set_config_option'
  if method == 'session/set_mode' then
    params.modeId = value
  elseif method == 'session/set_model' then
    params.modelId = value
  else
    params.configId = option.id
    params.value = value
  end

  self.client:request(method, params, function(err, result)
    if err then
      return vim.notify('AcpAgent: ' .. (err.message or vim.inspect(err)), vim.log.levels.ERROR)
    end
    if result and result.configOptions then
      self.config_options = result.configOptions
    else
      option.currentValue = value
    end
    self:redraw()
  end)
end

-- ---------------------------------------------------------------------------
-- Statusline
-- ---------------------------------------------------------------------------

--- Name of the model in use. Claude's "Default (recommended)" model says
--- which model it is only in its description, e.g. "Opus 5.5".
function Session:model_name()
  local option = self:config_option('model')
  if not option then
    return nil
  end
  for _, item in ipairs(option.options or {}) do
    if item.value == option.currentValue then
      local description = item.description or ''
      if item.value == 'default' and description ~= '' then
        return description:match('^(.-)%s+·') or description
      end
      return item.name or item.value
    end
  end
  return option.currentValue
end

--- Context usage of the session: `{ used, size, percent }` (size and percent
--- may be nil), or nil before the agent reported any.
function Session:context_usage()
  local usage = self.usage
  if not (usage and usage.used and usage.used > 0) then
    return nil
  end
  local percent = (usage.size and usage.size > 0) and math.floor(usage.used / usage.size * 100) or nil
  return { used = usage.used, size = usage.size, percent = percent }
end

--- The profile's rate limit windows that are still current:
--- `{ five_hour = { percent, resets_in }, seven_day = { ... } }`, `resets_in`
--- in seconds (nil when unknown). A window past its reset time is left out
--- until the next update.
function Session:rate_limits()
  local result = {}
  for name, info in pairs(usage_store.rate_limits(self.profile_name)) do
    if info.utilization and (not info.resetsAt or info.resetsAt > os.time()) then
      result[name] = {
        percent = math.floor(info.utilization * 100 + 0.5),
        resets_in = info.resetsAt and (info.resetsAt - os.time()) or nil,
      }
    end
  end
  return result
end

--- Display name of the current value of a select option (`Manual` for mode `default`).
function Session:option_label(name)
  local option = self:config_option(name)
  if not option or not option.currentValue then
    return nil
  end
  for _, item in ipairs(option.options or {}) do
    for _, value in ipairs(item.options or { item }) do
      if value.value == option.currentValue then
        return value.name or value.value
      end
    end
  end
  return option.currentValue
end

return M
