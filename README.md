# acp-agent.nvim

AI agent sessions inside Neovim, over the [Agent Client Protocol](https://agentclientprotocol.com) (ACP). Runs Claude Code (or any other ACP agent) without a terminal UI:

- Every session is a plain **markdown or org file** you keep. The plugin appends the conversation to it; resume it later, from Neovim or from the agent's own CLI.
- You type in a small **prompt split** under the transcript, with `@file` and `/command` completion.
- **Permissions, plan approvals and the agent's questions** open as floating pickers. Plans are kept at the top of the session file.
- The agent can use Neovim through a built-in **MCP server**: ask you questions, read your open buffers, selection and diagnostics, open files, show diffs, fill the quickfix list.
- **Guard rails:** a trust prompt per folder (showing the project's agent config), a minimal environment for the agent (no ssh agent, no API keys, no Neovim socket) with a tool to ask you for more, per-session command grants.

Requires **Neovim 0.12+**.

## Install

With `vim.pack` (Neovim 0.12):

```lua
vim.pack.add({ 'https://github.com/kristijanhusak/acp-agent.nvim' })
```

With lazy.nvim:

```lua
{ 'kristijanhusak/acp-agent.nvim', cmd = 'AcpAgent', opts = {} }
```

For Claude Code, install the ACP adapter:

```sh
npm install -g @agentclientprotocol/claude-agent-acp
```

Then run `:checkhealth acp_agent`.

## Usage

`:AcpAgent` toggles the chat (and starts a session when there is none). Type in the prompt and send it with `<CR>` (normal mode), `<C-s>` or `:w`.

| Command | |
|---|---|
| `:AcpAgent` | toggle the chat of the current tab |
| `:AcpAgent new [profile]` | start a session (asks for the profile and a name) |
| `:AcpAgent resume` | reopen a session from its file (the current buffer, or a picker) |
| `:AcpAgent sessions` | switch between running sessions |
| `:AcpAgent cancel` | cancel the current turn |
| `:AcpAgent mode\|model\|effort [value]` | switch the agent's mode, model or effort |
| `:AcpAgent config` | pick any option the agent exposes |
| `:AcpAgent plan` | jump to the session's plan |
| `:AcpAgent queue` | prompts queued while the agent works (`d` remove, `<CR>` edit) |
| `:AcpAgent history` | pick a previous prompt |
| `:AcpAgent add` | add `@file` (or the selected lines) to the prompt |
| `:AcpAgent rename [name]` | rename the session (file name follows) |
| `:AcpAgent trust` / `untrust` | trust the current folder / remove it |
| `:AcpAgent close` | stop the agent and close the chat |
| `:AcpAgent archive [name\|older 30d]` | hide a session from `resume` (current session, a named one, or every session without activity for 30 days) |
| `:AcpAgent resume archived` | pick an archived session and resume it (it stays archived) |
| `:AcpAgent unarchive [name]` | show an archived session in `resume` again |
| `:AcpAgent delete [name]` | delete a session file (asks first; Claude's own copy too, per `delete_claude_session`) |

## Configuration

`setup()` is optional. Defaults:

```lua
require('acp_agent').setup({
  -- Session files: <dir>/<profile name>/YYYY-MM-DD-HHMM-<title>.md
  dir = vim.fn.stdpath('data') .. '/acp-agent/sessions',
  -- History, trusted folders, last known usage.
  data_dir = vim.fn.stdpath('data') .. '/acp-agent',
  format = 'markdown', -- or 'org'
  -- Turn headers, e.g. agent = '%title% %model% %effort% %mode% %datetime%'
  headers = { user = nil, agent = nil }, -- nil: 'You <time>', 'Claude (Opus 5.6 Medium) <time>'
  markdown = {
    highlight = 'auto', -- 'treesitter' | 'syntax' | 'auto'
    max_lines = 5000,   -- 'auto': switch to 'syntax' past this
  },
  global_statusline = false,
  default_agent = nil, -- profile for :AcpAgent new without asking
  prompt_height = 8,
  -- LSP servers in prompts: the enabled ones for the prompt's filetype, + include, - exclude
  prompt_lsp = { auto = true, include = {}, exclude = {} },
  agents = { claude = require('acp_agent.profiles').claude() },
  session_commands = {},
  delete_claude_session = 'ask', -- :AcpAgent delete: also remove Claude's copy? 'ask' | true | false
  notify = { cmd = { 'notify-send', '--app-name=Neovim' }, fn = nil, only_unfocused = true, question = true, turn_end = true },
  picker = 'vim_ui_select', -- 'snacks_picker' | 'fzf_lua' | 'custom'
  custom_picker = nil,      -- function(entries, opts, on_choice) for 'custom'
  keymaps = { prefix = '<leader>a', toggle = 'a', new = 'n', --[[ ... ]] }, -- or false
  -- buffer_keymaps, float, env_keep: see lua/acp_agent/config.lua
})
```

See `:help acp-agent` for every option.

### Agent profiles

```lua
local profiles = require('acp_agent.profiles')
require('acp_agent').setup({
  agents = {
    claude = profiles.claude(),
    -- A second Claude account (its own CLAUDE_CONFIG_DIR) with its own folder:
    work = profiles.claude({ label = 'work', config_dir = '~/.claude-work', dir = '~/work/agent-sessions' }),
    -- Any ACP agent:
    gemini = { label = 'gemini', title = 'Gemini', cmd = { 'gemini', '--acp' } },
  },
})
```

### Markdown or org

Markdown (the default) needs nothing else. Long transcripts get slow with tree-sitter while the agent streams (every change reparses the inline markup), so `markdown.highlight = 'auto'` switches to Vim's regex syntax past `max_lines`. Use `'syntax'` to never use tree-sitter in transcripts.

Org transcripts stay fast at any length. For highlighting, [org-lsp](https://github.com/kristijanhusak/org-lsp) is recommended; once it is enabled, prompts get it too (see below). Org-lsp reads its own configuration for the transcript like for any org file; tables are aligned the way org-lsp aligns them.

```lua
require('acp_agent').setup({ format = 'org' })
```

### Turn headers

Each turn in the transcript starts with a header, `You [datetime]` and `Claude (Opus 5.6 Medium) [datetime]` by default. `headers` changes the text of either:

```lua
headers = {
  user = 'You %datetime%',
  agent = '%title% %model% %effort% %mode% %datetime%', -- Claude Opus 5.6 Medium Auto [2026-12-23 Wed 15:30]
},
```

`%title%` is the profile's `title` (`Claude`), `%profile%` its name in `agents`, `%label%` its label. The values are those at the time the prompt is sent; empty ones are left out. `%datetime%` is `[2026-12-23 Wed 15:30]` in org and `2026-12-23 15:30` in markdown.

### LSP in prompts

`vim.lsp.enable()` never attaches to the prompt (it has a `buftype`), so the plugin starts the servers itself. By default (`prompt_lsp.auto = true`) these are the servers you enabled with `vim.lsp.enable()` that would attach to a file of the prompt's filetype: those whose `filetypes` include `org` or `markdown`, and those without `filetypes` (like a buffer-words completion server). `include` adds servers that aren't enabled; `exclude` leaves some out:

```lua
prompt_lsp = { exclude = { 'marksman' } }, -- no markdown diagnostics in prompts
prompt_lsp = { auto = false, include = { 'org_lsp' } }, -- only these
```

The plugin's own completion server (`@files`, `/commands`) always runs. `:checkhealth acp_agent` lists the servers prompts get.

### Keymaps

Global keymaps are a `prefix` (default `<leader>a`) plus one key per action:

| Key | Action | Key | Action | Key | Action |
|---|---|---|---|---|---|
| `a` | toggle | `e` | effort | `f` | sessions |
| `n` | new | `p` | mode | `z` | close |
| `c` | cancel | `o` | config | `s` | plan |
| `m` | model | `h` | history | `d` | add (also visual) |
| `r` | resume | `R` | rename | `q` | queue |

Change `prefix` and every key follows; change, disable (`false`) or add single actions; or turn all of them off:

```lua
keymaps = { prefix = '<leader>c', cancel = false, trust = 't' },
keymaps = false, -- no global keymaps
```

Without `setup()`, the defaults are created at startup, skipping keys you already mapped.

Keys inside the chat (`buffer_keymaps`): in the prompt `<CR>`/`<C-s>` send, `<C-c>` cancel, `<Up>`/`<Down>` history, `<C-k>` to the transcript; in the transcript `i` to the prompt, `<C-j>` too (normal mode), `q` close, `<C-c>` cancel.

### Statusline

The chat is a transcript window with the prompt in a split below it; each keeps your statusline. With `global_statusline = true`, a tab that shows a chat uses `laststatus=3`, so both share one statusline (other tabs keep yours).

`require('acp_agent.statusline')` has helpers for any statusline. Each returns text for the current session (the chat window's own, when drawn there), `''` when there is nothing to show, with `%` escaped:

| Helper | Example |
|---|---|
| `profile()`, `label()` | `claude`, `personal` |
| `model()`, `effort()`, `mode()` | `Opus 5.5`, `high`, `Manual` |
| `status()` | `Working`, `Starting`, `Waiting for you`, `Idle`, `Stopped` |
| `activity()` | `⠋ Working` (spinner while busy, `''` when idle) |
| `queue()` | `󰒲 2 queued` |
| `todos()` | `3/5` (the agent's todo plan) |
| `context()` | `ctx 20k (2%)` |
| `limits()` | `5h 57% (2h13m) · wk 12%` (Claude rate limits, time until the 5h reset) |
| `usage()` | `context()` and `limits()` together |
| `title()`, `file()`, `cwd()` | session title, file name, the agent's folder |
| `parts()` | `{ info, usage, progress }` for three sections |
| `render()` | a complete statusline |
| `is_chat(buf?)`, `has_session()` | conditions for components |
| `data()` | the raw values (numbers, not text) to format yourself |

lualine:

```lua
local agent = require('acp_agent.statusline')
require('lualine').setup({
  sections = {
    lualine_c = { { agent.model, cond = agent.is_chat }, { agent.mode, cond = agent.is_chat } },
    lualine_x = { { agent.activity, cond = agent.is_chat }, { agent.usage, cond = agent.is_chat } },
  },
})
```

A plain statusline, only in chat windows:

```lua
vim.api.nvim_create_autocmd('BufWinEnter', {
  callback = function()
    if vim.b.agent_session then
      vim.wo.statusline = "%!v:lua.require'acp_agent.statusline'.render()"
    end
  end,
})
```

Or pick pieces: `"%{%v:lua.require'acp_agent.statusline'.model()%} %{%v:lua.require'acp_agent.statusline'.usage()%}"`. The spinner advances while the agent works, which redraws the statusline.

### Events

`User` autocommands, with `data` in the callback's `args.data`:

- `AcpAgentSessionStart`: `{ session, profile, cwd, file }`
- `AcpAgentQuestion`: `{ session, profile, title }` (a permission, plan approval or question waits)
- `AcpAgentTurnEnd`: `{ session, profile, stop_reason, error, queued }`

### Pickers

Every list to choose from (profile, resume, sessions, prompt history, agent options) uses the `picker` option:

| `picker` | |
|---|---|
| `'vim_ui_select'` | `vim.ui.select` (default; uses whatever UI you registered for it) |
| `'snacks_picker'` | [Snacks](https://github.com/folke/snacks.nvim) picker, with a preview of session files |
| `'fzf_lua'` | [fzf-lua](https://github.com/ibhagwan/fzf-lua), with a preview of session files |
| `'custom'` | your `custom_picker` function |

If Snacks or fzf-lua can't be loaded, you get a warning (once) and `vim.ui.select` is used.

A custom picker is `function(entries, opts, on_choice)`. Each entry has `text` (to display), `idx`, `value` (the original item) and, for resume and sessions, `file` and/or `buf` to preview. `opts` is `{ prompt, kind }`. Call `on_choice(entry)`, or `on_choice(nil)` on cancel:

```lua
require('acp_agent').setup({
  picker = 'custom',
  custom_picker = function(entries, opts, on_choice)
    vim.ui.select(entries, {
      prompt = opts.prompt,
      format_item = function(entry) return entry.text end,
    }, on_choice)
  end,
})
```

## Security model

- **Trust:** before an agent starts in a folder, you confirm it after seeing the project's agent config (Claude settings, hooks, MCP servers, and the project scripts they name). Trust covers the folder and its subfolders, as in Claude, and is per config: when the config or one of those scripts changes, you are asked again.
- **Environment:** the agent gets only `env_keep` (PATH, HOME, locale, XDG folders, …). It asks for anything else with the `request_env` tool; granted values go to a private file it sources, so they stay out of the transcript. The agent is told never to read them out, but it can: grant only what you would hand it.
- **Session grants:** `session_commands = { 'docker' }` adds "Yes, for this session" to permission prompts for plain single commands of those programs.
- These keep honest use behind a question; they don't stop a determined agent. Use the agent's own sandbox for that.

## Development

See [DEVELOPMENT.md](DEVELOPMENT.md) for how it works inside. Tests: `nvim --headless --clean -l tests/run.lua`. Style: `stylua .`.

## License

MIT
