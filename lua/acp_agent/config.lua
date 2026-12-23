local profiles = require('acp_agent.profiles')

local M = {}

--- The notification command of this platform: notify-send on Linux and the
--- BSDs, nil (no notifications) elsewhere. macOS users can set `notify.fn`.
local function default_notify_cmd()
  if vim.fn.has('mac') == 1 or vim.fn.has('win32') == 1 then
    return nil
  end
  return { 'notify-send', '--app-name=Neovim' }
end

M.defaults = {
  -- Where session transcripts are stored. Each profile gets its own folder in
  -- it, `<dir>/<profile name>`, unless the profile sets `dir`.
  dir = vim.fs.joinpath(vim.fn.stdpath('data'), 'acp-agent', 'sessions'),
  -- The plugin's own state: prompt history, trusted folders, last known usage.
  data_dir = vim.fs.joinpath(vim.fn.stdpath('data'), 'acp-agent'),
  -- Format of new session files: 'markdown' (.md) or 'org' (.org). A profile
  -- can set its own `format`. Existing files keep theirs (by extension).
  format = 'markdown',
  -- Turn headers in the transcript, with the values at the time the prompt is
  -- sent: %title% (the profile's `title`, 'Claude'), %profile% (its name),
  -- %label%, %model%, %effort%, %mode%, %datetime%. Empty values are left out.
  -- nil: the format's own, 'You %datetime%' and
  -- '%title% (%model% %effort%) %datetime%' (with a `·` before the time in
  -- markdown).
  -- e.g. agent = '%title% %model% %effort% %mode% %datetime%'
  headers = {
    user = nil,
    agent = nil,
  },
  markdown = {
    -- How markdown transcripts are highlighted:
    --   'treesitter'  tree-sitter (markdown + markdown_inline): hidden markup,
    --                 but every change reparses, which gets slow on long
    --                 transcripts while the agent streams
    --   'syntax'      Vim's regex syntax: fast at any size, less concealing
    --   'auto'        tree-sitter, switching to 'syntax' once the transcript
    --                 is longer than `max_lines`
    highlight = 'auto',
    max_lines = 5000,
  },
  -- A chat tab uses the global statusline ('laststatus' 3), so the transcript
  -- and the prompt share one statusline; other tabs keep yours. Off: the
  -- prompt is a plain split and 'laststatus' is never touched.
  global_statusline = false,
  -- Profile used by `:AcpAgent new` without arguments. nil = always ask.
  default_agent = nil,
  -- Height of the prompt split under the transcript.
  prompt_height = 8,
  history_max = 500,
  -- LSP servers in prompt buffers. vim.lsp.enable() never attaches to them
  -- (the prompt has a 'buftype'), so the plugin starts them. The plugin's own
  -- agent_lsp (@files, /commands) always runs.
  prompt_lsp = {
    -- Servers enabled with vim.lsp.enable() that would attach to a file of
    -- the prompt's filetype: those whose `filetypes` include it, and those
    -- without `filetypes` (they serve every buffer).
    auto = true,
    -- More configs from vim.lsp.config, started also when not enabled.
    include = {},
    -- Never these (names), also when included or enabled.
    exclude = {},
  },
  -- Largest size of a question float, as a fraction of the editor width and height.
  float = {
    -- Smallest size of a question float, so short questions get a readable float too.
    min_size = 0.5,
    max_size = 0.5,
    -- Plan approval floats hold a whole plan, so they may grow larger.
    plan_max_size = 0.8,
  },
  -- Picker for every list to choose from (profile, resume, sessions, history,
  -- agent options): 'vim_ui_select', 'snacks_picker', 'fzf_lua' or 'custom'.
  -- Snacks and fzf-lua preview session files; when the plugin is missing,
  -- vim.ui.select is used, with a warning.
  picker = 'vim_ui_select',
  -- With picker = 'custom': function(entries, opts, on_choice), see picker.lua.
  custom_picker = nil,
  -- Environment variables the agent process gets from Neovim's environment
  -- (an allow-list of what it can't work without): Lua patterns, each matched
  -- against the whole name. Anything else the agent asks for with the MCP tool
  -- request_env, which always asks the user, also in auto and bypass mode
  -- (see envgrant.lua). Left out that way: API keys and tokens, SSH_AUTH_SOCK
  -- (your ssh key: any repo, any server), DBUS_SESSION_BUS_ADDRESS (keyring,
  -- systemd --user), WAYLAND_DISPLAY/DISPLAY (clipboard, screenshots). NVIM,
  -- this Neovim's socket, is never handed out. A profile's own `env` is added
  -- afterwards. A list given in setup() replaces this one. Claude's Bash tool
  -- also applies what ~/.zshrc exports, so don't export secrets there.
  env_keep = {
    'PATH',
    'HOME',
    'USER',
    'LOGNAME',
    'SHELL',
    'TMPDIR',
    'TZ',
    'LANG',
    'LANGUAGE',
    'LC_.*',
    'TERM',
    'TERMINFO',
    'COLORTERM',
    'XDG_RUNTIME_DIR',
    'XDG_CONFIG_HOME',
    'XDG_DATA_HOME',
    'XDG_STATE_HOME',
    'XDG_CACHE_HOME',
    'XDG_CONFIG_DIRS',
    'XDG_DATA_DIRS',
  },
  -- Programs whose shell commands can be allowed for the rest of a session:
  -- the permission float gets "Yes, for this session: <program> commands".
  -- Only a plain single command is allowed that way (nothing chained, piped,
  -- substituted or redirected into a file), and the grant ends when the
  -- session stops. docker can mount any folder, so only grant it for
  -- sessions you watch.
  -- e.g. { 'docker' }
  session_commands = {},
  -- :AcpAgent delete removes the transcript. Claude also keeps its own copy
  -- of the session (what `claude --resume` reads): 'ask' (asked in the delete
  -- question), true (always removed too) or false (always kept).
  delete_claude_session = 'ask',
  -- Desktop notifications. Set to false to disable them all.
  notify = {
    -- notify-send style command: called with `--urgency=…`, `--`, title, body.
    -- Default: notify-send where it exists (not on macOS or Windows).
    cmd = default_notify_cmd(),
    -- Or a function that sends it: `fn(title, body, urgency)`, urgency
    -- 'critical' (questions) or 'normal' (turn end). Replaces `cmd`.
    fn = nil,
    -- Only notify while Neovim doesn't have focus.
    only_unfocused = true,
    -- A permission, plan approval, ask_user or trust question is waiting.
    question = true,
    -- The agent finished a turn and waits for the next prompt.
    turn_end = true,
  },
  -- Agent profiles, see profiles.lua. Given agents replace these.
  agents = {
    claude = profiles.claude(),
    -- Another Claude account:
    -- work = profiles.claude({ label = 'work', config_dir = '~/.claude-work' }),
    -- Any other ACP agent works as a profile too, e.g.
    -- gemini = { label = 'gemini', title = 'Gemini', cmd = { 'gemini', '--acp' } },
  },
  -- Buffer-local keymaps. Each action takes:
  --   'x'                        a key in normal mode
  --   { 'x', 'y' }               several keys in normal mode
  --   { n = 'x', i = { 'y' } }   keys per mode
  --   false                      no mapping
  -- The hint bars (float footers) are built from these.
  buffer_keymaps = {
    prompt = {
      send = { n = { '<CR>', '<C-s>' }, i = '<C-s>' },
      cancel = { n = '<C-c>', i = '<C-c>' },
      -- In insert mode, history keys fall through to the completion menu when it is open.
      history_prev = { n = '<Up>' },
      history_next = { n = '<Down>' },
      -- Up to the transcript (like <C-w>k).
      focus_transcript = { n = '<C-k>' },
    },
    transcript = {
      cancel = '<C-c>',
      close = 'q',
      focus_prompt = 'i',
      -- Down to the prompt, staying in normal mode, and opening it again if
      -- it was closed (the way back is the prompt's `focus_transcript`).
      goto_prompt = '<C-j>',
    },
    -- Question float (permissions, ask_user, trust). Options can always be picked with 1-9.
    question = {
      confirm = '<CR>',
      cancel = { '<Esc>', 'q' },
      toggle = '<Space>',
      other = 'o',
    },
    queue = {
      remove = 'd',
      edit = '<CR>',
      close = { 'q', '<Esc>' },
    },
  },
  -- Global keymaps: `prefix` .. key for each :AcpAgent action (`add` is also
  -- mapped in visual mode). Change `prefix` and every key follows; set an
  -- action to another key, or to false to leave it unmapped, or add any other
  -- action (`trust = 't'`). `keymaps = false`: no global keymaps at all.
  keymaps = {
    prefix = '<leader>a',
    toggle = 'a',
    new = 'n',
    cancel = 'c',
    model = 'm',
    effort = 'e',
    mode = 'p',
    config = 'o',
    history = 'h',
    resume = 'r',
    sessions = 'f',
    close = 'z',
    plan = 's',
    add = 'd',
    queue = 'q',
    rename = 'R',
    -- The session of the current chat (or a picker).
    archive = 'A',
    delete = 'D',
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  opts = opts or {}
  M.options = vim.tbl_deep_extend('force', M.defaults, opts)
  -- Lists, so tbl_deep_extend would merge them with the default by index.
  for _, key in ipairs({ 'env_keep', 'session_commands' }) do
    if opts[key] then
      M.options[key] = opts[key]
    end
  end
  local prompt_lsp = opts.prompt_lsp
  if type(prompt_lsp) == 'table' then
    if vim.islist(prompt_lsp) and #prompt_lsp > 0 then
      -- A plain list of names: the servers to include.
      prompt_lsp = { include = prompt_lsp }
      M.options.prompt_lsp = vim.tbl_extend('force', M.defaults.prompt_lsp, prompt_lsp)
    end
    for _, key in ipairs({ 'include', 'exclude' }) do
      if prompt_lsp[key] then
        M.options.prompt_lsp[key] = prompt_lsp[key]
      end
    end
  end
  -- Given agents replace the default ones (a merge would keep the default
  -- `claude` profile next to them, or mix two profiles' fields).
  if opts.agents then
    M.options.agents = opts.agents
  end
  if type(opts.notify) == 'table' and opts.notify.cmd then
    M.options.notify.cmd = opts.notify.cmd
  end
  M.validate()
  -- A buffer keymap given by the user replaces the default keys of that action
  -- (tbl_deep_extend would merge key lists by index).
  for group, actions in pairs(opts.buffer_keymaps or {}) do
    for action, spec in pairs(actions) do
      M.options.buffer_keymaps[group][action] = spec
    end
  end
end

--- Check the options, with an error naming the wrong one.
function M.validate()
  local o = M.options
  vim.validate('format', o.format, function(v)
    return v == 'markdown' or v == 'org'
  end, "'markdown' or 'org'")
  vim.validate('headers', o.headers, 'table')
  for _, role in ipairs({ 'user', 'agent' }) do
    if o.headers[role] ~= nil then
      vim.validate('headers.' .. role, o.headers[role], require('acp_agent.header').check)
    end
  end
  vim.validate('markdown.highlight', o.markdown.highlight, function(v)
    return v == 'treesitter' or v == 'syntax' or v == 'auto'
  end, "'treesitter', 'syntax' or 'auto'")
  vim.validate('markdown.max_lines', o.markdown.max_lines, 'number')
  vim.validate('agents', o.agents, 'table')
  for name, profile in pairs(o.agents) do
    vim.validate('agents.' .. name .. '.cmd', profile.cmd, 'table')
  end
  vim.validate('dir', o.dir, 'string')
  vim.validate('data_dir', o.data_dir, 'string')
  vim.validate('keymaps', o.keymaps, function(v)
    return v == false or type(v) == 'table'
  end, 'a table or false')
  if o.keymaps then
    vim.validate('keymaps.prefix', o.keymaps.prefix, 'string')
    for action, key in pairs(o.keymaps) do
      if action ~= 'prefix' then
        vim.validate('keymaps.' .. action, key, function(v)
          return v == false or type(v) == 'string'
        end, 'a key (string) or false')
      end
    end
  end
  vim.validate('notify', o.notify, { 'table', 'boolean' })
  vim.validate('delete_claude_session', o.delete_claude_session, function(v)
    return v == 'ask' or v == true or v == false
  end, "'ask', true or false")
  vim.validate('prompt_lsp', o.prompt_lsp, 'table')
  vim.validate('prompt_lsp.auto', o.prompt_lsp.auto, 'boolean')
  vim.validate('prompt_lsp.include', o.prompt_lsp.include, 'table')
  vim.validate('prompt_lsp.exclude', o.prompt_lsp.exclude, 'table')
  vim.validate('picker', o.picker, function(v)
    return vim.tbl_contains(require('acp_agent.picker').backends, v)
  end, "'vim_ui_select', 'snacks_picker', 'fzf_lua' or 'custom'")
  if o.picker == 'custom' then
    vim.validate('custom_picker', o.custom_picker, 'function')
  end
end

--- Path of a file in the plugin's state folder (`data_dir`).
function M.data_path(name)
  return vim.fs.joinpath(vim.fs.normalize(M.options.data_dir), name)
end

--- Normalize a buffer keymap spec to `{ mode = { lhs, ... } }`.
local function key_modes(spec)
  if not spec then
    return {}
  end
  if type(spec) == 'string' then
    return { n = { spec } }
  end
  if vim.islist(spec) then
    return { n = spec }
  end
  local result = {}
  for mode, keys in pairs(spec) do
    result[mode] = type(keys) == 'string' and { keys } or keys
  end
  return result
end

--- Call `fn(mode, lhs)` for every key of `buffer_keymaps[group][action]`.
function M.each_key(group, action, fn)
  local spec = (M.options.buffer_keymaps[group] or {})[action]
  for mode, keys in pairs(key_modes(spec)) do
    for _, lhs in ipairs(keys) do
      fn(mode, lhs)
    end
  end
end

--- Key to show in a hint for an action: the first insert-mode key, else the
--- first normal-mode key, else nil (not mapped).
function M.hint_key(group, action)
  local modes = key_modes((M.options.buffer_keymaps[group] or {})[action])
  return (modes.i and modes.i[1]) or (modes.n and modes.n[1]) or nil
end

--- ` a send · b cancel ` from `{ { action, label }, ... }`, skipping unmapped actions.
function M.hint(group, items)
  local parts = {}
  for _, item in ipairs(items) do
    local key = M.hint_key(group, item[1])
    if key then
      table.insert(parts, key .. ' ' .. item[2])
    end
  end
  return table.concat(parts, ' · ')
end

function M.profile(name)
  local profile = M.options.agents[name]
  if profile then
    profile.name = name
  end
  return profile
end

--- Folder for the session files of a profile: the profile's own `dir`, or
--- `<dir>/<profile name>`.
function M.session_dir(name)
  local profile = M.profile(name)
  if profile and profile.dir then
    return vim.fs.normalize(profile.dir)
  end
  return vim.fs.joinpath(vim.fs.normalize(M.options.dir), name)
end

--- Environment for an agent process of `profile`: the `env_keep` names from
--- Neovim's own, plus the profile's `env`. Pass it with
--- `clear_env = true`; `env` alone only adds to Neovim's environment.
---@return table<string, string>
function M.agent_env(profile)
  local env = {}
  for name, value in pairs(vim.fn.environ()) do
    for _, pattern in ipairs(M.options.env_keep or {}) do
      if name:match('^' .. pattern .. '$') then
        env[name] = value
        break
      end
    end
  end
  for name, value in pairs(profile.env or {}) do
    env[name] = value
  end
  return env
end

function M.profile_names()
  local names = vim.tbl_keys(M.options.agents)
  table.sort(names)
  return names
end

return M
