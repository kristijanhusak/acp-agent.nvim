-- Helpers that build agent profiles (`config.options.agents`).
--
--   agents = {
--     claude = require('acp_agent.profiles').claude(),
--     work = require('acp_agent.profiles').claude({ label = 'work', config_dir = '~/.claude-work' }),
--   }
--
-- A profile is a table with `cmd` (argv), and optionally `label`, `title`,
-- `env`, `session_meta`, `dir` and `format`. Any ACP agent works:
--   gemini = { label = 'gemini', title = 'Gemini', cmd = { 'gemini', '--acp' } }

local M = {}

--- Neovim MCP tools allowed without a permission prompt (see mcp/tools.lua).
--- The read-only ones still ask for a file outside the project themselves.
M.safe_nvim_tools = {
  'mcp__nvim__ask_user',
  'mcp__nvim__get_open_buffers',
  'mcp__nvim__get_editor_context',
  'mcp__nvim__get_selection',
  'mcp__nvim__get_diagnostics',
  -- Asks the user itself, in every mode (see mcp/tools.lua).
  'mcp__nvim__request_env',
}

--- Appended to the system prompt of Claude profiles: how to reach the user
--- and how to get what the minimal environment leaves out.
M.system_hint = 'When you need the user to choose between options or answer a clarifying question, '
  .. 'use the mcp__nvim__ask_user tool. The user is working inside Neovim. '
  .. 'Your environment only has the basic variables: no SSH agent (so no git or ssh over ssh), no display, '
  .. 'no D-Bus, no API keys or tokens. When a command needs one of them, ask for it with the '
  .. 'mcp__nvim__request_env tool instead of looking for it elsewhere.'

---@class acp_agent.ClaudeProfileOpts
---@field label? string Shown in pickers and the statusline (default 'claude')
---@field config_dir? string CLAUDE_CONFIG_DIR, one per Claude account (default: Claude's own, ~/.claude)
---@field cmd? string[] The adapter (default `{ 'claude-agent-acp' }`, npm `@agentclientprotocol/claude-agent-acp`)
---@field env? table<string, string> Added to the agent's environment
---@field append_system_prompt? string|false Appended to the system prompt (default M.system_hint, false: nothing)
---@field allowed_tools? string[] Tools that run without asking (default M.safe_nvim_tools)
---@field dir? string Folder for this profile's session files
---@field format? 'markdown'|'org' Format of this profile's new sessions

--- Profile for Claude Code through the claude-agent-acp adapter.
---@param opts? acp_agent.ClaudeProfileOpts
function M.claude(opts)
  opts = opts or {}
  local env = {
    -- ask_user waits for a human, so don't let the MCP call time out.
    MCP_TOOL_TIMEOUT = tostring(24 * 60 * 60 * 1000),
  }
  if opts.config_dir then
    env.CLAUDE_CONFIG_DIR = vim.fs.normalize(opts.config_dir)
  end
  local meta = {
    -- Only tools that ask the user or read what the user opened (in the
    -- project; outside it they ask) run without a permission prompt. open_file, show_diff and set_quickfix ask like any MCP tool in
    -- the CLI (yes / don't ask again / no), through session/request_permission.
    claudeCode = { options = { allowedTools = opts.allowed_tools or M.safe_nvim_tools } },
  }
  local hint = opts.append_system_prompt
  if hint == nil then
    hint = M.system_hint
  end
  if hint then
    meta.systemPrompt = { append = hint }
  end
  return {
    label = opts.label or 'claude',
    title = 'Claude',
    cmd = opts.cmd or { 'claude-agent-acp' },
    env = vim.tbl_extend('force', env, opts.env or {}),
    -- Passed as `_meta` on session/new. Forwarded to the Claude Agent SDK by the adapter.
    session_meta = meta,
    dir = opts.dir,
    format = opts.format,
    -- Where Claude keeps this account's own copy of its sessions
    -- (session_files.claude_files(), for :AcpAgent delete).
    claude_dir = vim.fs.normalize(opts.config_dir or (opts.env or {}).CLAUDE_CONFIG_DIR or '~/.claude'),
  }
end

return M
