# acp-agent.nvim: internals

How the plugin works, why it is built this way, and how it was tested. For installing and configuring it, see the README and `:help acp-agent`.

Runs Claude Code (or any other agent that speaks ACP) from Neovim, without a terminal UI:

- The session is a markdown or org file (see "Transcript format" and "Formats"). It is read-only in Neovim; the plugin appends to it.
- You type in a small prompt split under the transcript.
- The chat opens in a tab, the prompt in a split below the transcript. With `global_statusline` on, a tab that shows a chat uses the global statusline (`laststatus=3`); other tabs keep yours (see "Window layout").
- Tool calls are hidden from the transcript; the statusline shows the one running. To see everything (tool input and output, thinking), quit Neovim and resume the session in the Claude CLI (`claude --resume <session_id>` in the session's folder).
- Questions (permissions, plan approval, the agent's own questions) open as floating pickers.

`plugin/acp_agent.lua` defines `:AcpAgent` (after checking for Neovim 0.12+) and the default global keymaps (`keymaps.lua`, which loads only `config.lua`); `lua/acp_agent/init.lua` loads on the first use, and `setup()` is optional. Every list to choose from goes through `picker.lua` (see "Pickers"). A statusline can be built from `require('acp_agent').statusline_parts()` and `.session_cwd()`, or use the ready-made `.statusline()` (see "Statusline").

## Transport: ACP

ACP is the [Agent Client Protocol](https://agentclientprotocol.com): JSON-RPC 2.0 over the agent's stdin/stdout, one JSON message per line. The default profile is `claude`: `claude-agent-acp`, the global npm package `@agentclientprotocol/claude-agent-acp`, built by `profiles.claude()`. More Claude accounts are more profiles with their own `config_dir` (`CLAUDE_CONFIG_DIR`).

Other ACP agents (gemini with `gemini --acp`, opencode with `opencode acp`) can be added as profiles; there is a commented example in `config.lua`. They aren't configured now. Gemini once passed a handshake test; neither was tested with prompts.

Facts about the Claude adapter, checked in the source of `claude-agent-acp` **0.113.0** (`dist/v1/acp-agent.js` and the modules next to it). It bundles Claude Code 2.1.331, about the same version as the native `claude` CLI. The model list and plan features come from that bundled CLI, so an outdated adapter means outdated models: 0.36.1 bundled 2.1.143, which still treated Sonnet 4.6 as the default.

- **Protocol:** we send `protocolVersion = 1`, which gets the adapter's v1 code path. It also has a v2 path (`dist/v2/`) with different update names, such as `user_message`; we don't use it.
- **Config options:** `configOptions` with ids `mode`, `model`, `effort` (category `thought_level`) and `fast` (category `speed`). They are set with `session/set_config_option`.
- **Default model:** the `default` model option ("Default (recommended)") gives the actual model only in its `description`, for example `Opus 5.5`. The model comes from `settings.json` `model` in the profile's `CLAUDE_CONFIG_DIR`. The personal account has none set, so it gets the account default (Opus 5.5). The work account has `"model": "opus"`.
- **Modes:** `default` (named "Manual"), `acceptEdits`, `plan`, `auto` and `bypassPermissions`. The personal account starts in `auto`.
- **Plan approval:** leaving plan mode arrives as `session/request_permission`, usually with `toolCall.rawInput.plan`, sometimes with an empty input (see "Plans").
- **AskUserQuestion:** it is turned off unless the client advertises `clientCapabilities.elicitation.form`. We don't advertise it; our MCP tool `ask_user` replaces it, and a `systemPrompt.append` in `config.lua` tells Claude to use it. Possible future step: implement ACP form elicitation and drop `ask_user` for Claude. Keep `ask_user` for other agents.
- **Notices:** warnings such as hook messages or a mode the plan doesn't allow are sent as `notice` updates, but only to clients that advertise `clientCapabilities.session.notices`. We don't advertise it, so they arrive as `agent_message_chunk` blockquotes (`> **Title:** description`) and end up in the transcript. That is intended.
- **stderr** carries debug lines (`[session/create] ... phase=...`) and an expected warning that `allowedTools` shadows `canUseTool` for the allowed `mcp__nvim__*` tools. The last 10 lines are kept and shown when the agent exits (see `session.lua`).
- **`_meta`:**
  - `_meta.claudeCode.options.*` is passed through to the Claude Agent SDK. We use it to set `allowedTools` to `profiles.safe_nvim_tools`: `ask_user`, `request_env` (it asks the user itself, in every mode) and the read-only editor tools (`get_open_buffers`, `get_editor_context`, `get_selection`, `get_diagnostics`) run without a permission prompt; for a file outside the project they ask themselves (see "MCP tool permissions"). `open_file`, `show_diff` and `set_quickfix` are not in the list, so they ask like any MCP tool in the CLI: the adapter sends `session/request_permission` with "Yes", "Yes, and don't ask again for … commands" (saved by Claude as an allow rule) and "No". The modes and the settings' allow/deny rules apply to them as usual. The request's `toolCall._meta.claudeCode.toolName` names the tool (`mcp__nvim__open_file`).
  - `_meta.systemPrompt = { append = ... }` is supported.
- **Reconnecting:** `session/load` replays the whole history as `user_message_chunk` and `agent_message_chunk` updates. `session/resume` reconnects without replaying.
- **Session id:** the ACP session id is the Claude session id, so `claude --resume <id>` opens the same conversation.
- **No trust dialog:** over ACP, Claude never shows its "Do you trust this folder?" dialog, but it still loads the project's settings, hooks and MCP servers, which run with your rights. That is why `trust.lua` exists, and why it is stricter than Claude's own check (see "Trust").

## Files

| File | What it does |
|---|---|
| `init.lua` | `setup()`, the `:AcpAgent {action} [arg]` command and its completion, `statusline_parts()` / `winbar()` / `session_cwd()`. Every action is a function in the `actions` table. |
| `config.lua` | Defaults and `setup()` (lists and `agents` replace the defaults instead of being merged; `validate()` checks the options). A profile has `label`, `title`, `cmd`, `env`, `session_meta` and optionally `dir` and `format`. `config.data_path(name)` is a file in `data_dir` (history, trust, usage). `config.session_dir(name)` gives a profile's folder for session files (see "Session files"). `config.agent_env(profile)` builds an agent's environment (see "Agent environment"). |
| `keymaps.lua` | Global keymaps (`prefix` .. key per action): `defaults()` at startup from `plugin/acp_agent.lua`, `create()` from `setup()`. |
| `profiles.lua` | `profiles.claude(opts)` builds a Claude profile (`label`, `config_dir`, `cmd`, `env`, `append_system_prompt`, `allowed_tools`, `dir`, `format`); `safe_nvim_tools` and `system_hint` are its defaults. |
| `header.lua` | Text of the turn headers: replaces `%model%` and the like in the `headers` templates (`text()`), and checks templates for `config.validate()` (`check()`). |
| `statusline.lua` | Statusline helpers: `data()` (raw values of `session.current()`) and text helpers built on it (`model()`, `mode()`, `activity()`, `context()`, `limits()`, `usage()`, `parts()`, `render()`, …), `%` escaped, `''` when empty. Each helper computes only the fields it shows (`lazy()`: a field is computed when first read); within one `parts()`/`render()` call the helpers share them, so a statusline computes each field once. There is no cache across calls: state changes between redraws (an answered question, a new mode) must show on the next one. `data()` stays a plain table with every field, for users. `init.lua`'s `statusline_parts()` and `statusline()` call `parts()` and `render()`. |
| `health.lua` | `:checkhealth acp_agent`: Neovim version, options, each profile's command, markdown parsers or org-lsp, `rg`/`fd`, the notification backend. |
| `acp.lua` | `Client`: spawns the agent with `vim.system` (with `clear_env`: `opts.env` is the whole environment) and handles JSON-RPC requests, responses and notifications. Requests from the agent get a `respond(result, err)` callback, which may be called later. Stdout is split into lines (one message each) without copying: the unfinished line is a list of chunks, joined once its newline arrives, and each chunk is searched only from where the last line ended. A message can be megabytes (a whole file in a diff, a long session replayed by `session/load`); joining the buffer on every chunk took 13 s for 3,000 messages plus one 5 MB line in small chunks, now 5 ms. |
| `session.lua` | The core. `Session` holds the client, its state and its `Chat`. It connects to the agent, handles `session/update`, runs turns, cancels, switches config options and builds the statusline text. It also keeps the registry: `sessions[key]`, the session shown in each tab (`vim.t.agent_session`, set by `Chat:open`), and the last used session. `M.current()` returns the session of the current buffer (`b:agent_session`, the transcript or prompt), then the tab's session, then the last used one, so `:AcpAgent` from a file tab jumps back to the chat. The buffer comes first because a statusline is evaluated with its own window's buffer as current. `M.list()` returns every session, the last used first (for `:AcpAgent sessions`). Updates come per streamed chunk, so the spinner and statusline are refreshed through `Session:request_redraw()`, at most every 50 ms. `tool_calls` keeps only each call's `{ title, kind }` (updates often leave them out), not its input or content, since an edit holds the whole old and new file. The agent's last 10 stderr lines (`stderr_tail`, reset on every connect) go into the error message when the agent exits. |
| `chat.lua` | UI. The transcript window shows the session file's buffer (`.md` or `.org`), kept `nomodifiable`, highlighted per `markdown.highlight` (`apply_highlight`, `check_highlight`; see "Formats"). The prompt is a scratch buffer in a split below the transcript window (see "Window layout"), with `buftype=acwrite`: `:w` (and so any save mapping) sends the prompt through `BufWriteCmd`, the same as `<C-s>`. `TextChanged`/`TextChangedI`/`BufLeave` keep it unmodified so a draft never blocks `:q`/`:qa`; `:wa` skips it for the same reason. Also: `'laststatus'` per tab, the spinner extmark, prompt history cycling, buffer-local keymaps (see "Keymaps"), and creating and saving the file. |
| `permission.lua` | Turns `session/request_permission` into a question. A shell command retried outside Claude's sandbox (`rawInput.dangerouslyDisableSandbox`, only with the sandbox on) gets ` (unsandboxed)` in its title and a warning comment above the command, like the CLI's "Bash command (unsandboxed)" (see "Claude permissions"). The context shown is the plan, a diff (`diff.lua`), the command, or the raw input. A plan is written to the transcript as soon as it arrives, and the decision when it is made (see "Plans"). **Session grants:** for a shell command whose program is in `config.session_commands` (empty by default, e.g. `{ 'docker' }`), the float adds "Yes, for this session: <program> commands" after "Yes". Picking it answers "Yes" and stores the program in `session.command_grants`; later requests for it in the session are answered "Yes" without asking, with `Yes (docker allowed for this session)` in the transcript. Only a plain single command qualifies (`session_program`): no `;`, `&`, `|`, backticks, `$(`, `<`, `>` or newlines (a `2>&1` is taken out first), so nothing runs along, and never a command marked unsandboxed. `fail()` and `disconnect()` drop the grants, and a resumed session starts without any. The CLI's own "don't ask again" would save a permanent rule in the project's `.claude/settings.local.json` instead. In auto mode Claude's classifier decides about most commands itself, so the float may not appear at all. |
| `picker.lua` | `select(items, opts, on_choice)` for every list to choose from, with the `picker` backend (vim.ui.select, Snacks, fzf-lua, custom); see Pickers. |
| `question.lua` | Floating picker with a queue. The float is at least `float.min_size` (0.5) of the editor (`columns`/`lines`) in each direction, so short questions get a readable float too, and grows with its content: width is the longest line + 2 (at least 60 columns), height counts wrapped lines (each line's display width is measured once, and counting stops at the largest height). Both are capped at `float.max_size` (0.5, so general questions are always half the editor) or `float.plan_max_size` (0.8) for plan approvals (`spec.max_size`); a plan float is between half and 80% of the editor. Longer content scrolls. The size and position come from `float_config(item)`, which runs again on `VimResized`, so an open question follows the editor when the terminal is maximized or restored (the line widths are measured once, when it opens). With context (plan, diff, command) the cursor starts at line 1; otherwise on the `cancel_index` option (the reject option), else the first one, so `<CR>` never allows by accident. The float takes focus right away, also while the user is typing elsewhere, so it ignores every key until it is *armed*: at least 300 ms after it opened (`input_delay_ms`) and once no key was pressed for 400 ms (`quiet_ms`, from a global `vim.on_key` timestamp; a dropped key restarts the wait). A digit or `<CR>` typed mid-sentence can't answer a question nobody has seen, and a typed `:` can't start a command line that the rest of the typing runs. Padding can't hide part of a request: runs of blank lines show as one `⋮ (N blank lines)` line (not in diffs, whose blank context lines are a space), and in shell commands a run of 16+ spaces inside a line shows as `⟨N spaces⟩`. With `spec.must_read` (permissions other than plans, `request_env`, files outside the project) the answer keys (digits, confirm, toggle, other) work only once the last line was in view (`line('w$')`, checked on `CursorMoved`/`WinScrolled` and at the key press); until then the footer says "Read to the end first (G)". Reject/cancel always works. Shared by permissions, `ask_user` and the trust prompt. Callback results are `{index}`, `{indices}`, `{other}` or `nil`. `question.cancel(owner)` cancels every question of a session. |
| `queue.lua` | `:AcpAgent queue` (`<leader>aq`): a float that lists the prompts queued while the agent is busy. `d` removes the one under the cursor. `<CR>` takes it out of the queue and puts it in the prompt window to edit, above any draft already there. `Session:queue_changed()` must be called after every change to `session.queue`; it re-renders the float and the statusline. On `VimResized` the open float is rendered again, so it stays centered and sized to the editor. |
| `diff.lua` | `diff.of(item)`: unified diff of a `diff` content item, for the permission float. |
| `trust.lua` | Workspace trust check run before a session starts, and by `:AcpAgent trust`. See "Trust". `start()` in `init.lua` normalizes the session folder, resolves symlinks (`trust.key`), refuses one that doesn't exist, and starts the session in the resolved folder. |
| `notify.lua` | Desktop notifications with `notify-send`. Tracks `FocusLost`/`FocusGained` and, by default, only notifies while Neovim is unfocused. Called from `question.ask` (every question, urgency `critical`) and at the end of `Session:run_turn` (urgency `normal`). Title and body come after `--`, since the body is the agent's text and could start with `-`. Configured with `config.options.notify`. |
| `usage.lua` | Last known usage in `<data_dir>/usage.json`: context `{ used, size }` per session id (the newest 300 are kept), and rate limit windows per profile. Updated in memory on every `usage_update`, written at the end of each turn and on exit. |
| `format/` | The session file formats. `format/init.lua` documents the interface and picks the module (`for_profile()`, `for_file()`); `format/markdown.lua` and `format/org.lua` hold everything format-specific: headers, file header, plan block, decision and answer blocks, converter of streamed agent text. `format/md_to_org.lua` converts the agent's markdown to org; `format/table.lua` aligns tables (org, and markdown for `markdown.lua`). See "Formats" and "Tables". |
| `markdown.lua` | `convert(text)`: the plan for the approval float, which stays markdown, with its tables aligned. |
| `lsp.lua` | `agent_lsp`, the in-process language server of the prompt buffers: `@files` and `/commands` completion. See "Prompt completion". |
| `session_files.lua` | Session files on disk: `list()` (every profile's folder, newest first, with header fields), `find(name)` (by file name without extension, the name commands complete), `archive`/`unarchive` (an `archived` header field: through the transcript buffer when the session runs, else in the file byte for byte, reloading buffers that show it; the file never moves, so links keep working), `older_than(days)` (not archived, not running, file unchanged that long), `claude_files(profile, id)` (Claude's copy of a session under the profile's `claude_dir`: `projects/*/<id>.jsonl`, `projects/*/<id>/`, `file-history/<id>/`, `session-env/<id>/`; found by listing folders, never a glob; only a plain id) and `delete(file, also_claude)` (also wipes its buffers and its `usage.json` entry). The actions are in `init.lua`: `archive [name|older <n>d]`, `unarchive [name]`, `delete [name]`; without a name they act on the chat of the current buffer or tab, or the session file in the current buffer, else a picker. `delete` refuses a session that is working or waiting, closes an idle one first, and asks per `delete_claude_session` ('ask': with Claude's copy / the transcript only / cancel). The resume picker leaves archived sessions out; `resume archived` shows only them (always the picker, not the current buffer's file), and resuming one keeps it archived. |
| `history.lua` | Prompt history in `<data_dir>/history.json`, newest first, shared by all sessions. |
| `envgrant.lua` | Environment variables granted with `request_env`: per session, `turn` or `session` scope, written as `export NAME='value'` lines to `stdpath('run')/acp-agent-env/<pid>-<session key>.sh` (folder 0700, file 0600). `end_turn` drops turn grants (called when a `session/prompt` response arrives), `clear` drops all (on `fail`, `disconnect` and Neovim exit); the file is removed when nothing is granted. `clean_stale` removes the files of Neovim processes that no longer exist (`uv.kill(pid, 0)`; EPERM counts as alive), once per Neovim when the first session starts: a killed or crashed Neovim never runs `clear`. |
| `mcp/server.lua` | Small HTTP MCP server built on `vim.uv` TCP. It listens on `127.0.0.1:<random port>/mcp/<session key>` and checks the bearer token of the session in the path (`server.token(key)`: 32 random bytes from `vim.uv.random` per session, compared in constant time; `server.revoke(key)` when the session closes), so one session can't call the tools as another (its folder, its mode, its transcript). Each POST is one JSON-RPC message, answered when the tool finishes, so tools can wait for the user. GET and DELETE return 405. Any local process can connect, so the server is strict before it trusts a client (see "MCP server limits"). |
| `mcp/tools.lua` | MCP tools: `ask_user`, `request_env` (see "Agent environment"), `get_open_buffers`, `get_editor_context`, `get_selection`, `get_diagnostics`, `open_file`, `set_quickfix`, `show_diff`. To add one, call `tool(name, description, schema, handler(args, session, done))`. "The editor" means the last normal window the user was in, tracked with `WinEnter`. File access (see "MCP tool permissions"): `open_file`, `show_diff` and `set_quickfix` refuse `scheme://` names. `open_file`/`show_diff` resolve the path (relative to the session folder, symlinks followed) and ask before touching a file outside the session folder. The read-only tools (`get_editor_context`, `get_selection`, `get_diagnostics`) only read named files (`is_file_buffer`: no `buftype`, not a transcript): never a terminal's scrollback, help, the log or another session's transcript. A file outside the session folder needs the user's OK first (`read_buffer`, through `check_access`). `reading_win()` has no fallback to the current window and checks the window's buffer at the time of the call. `ask_user` checks its `questions` before showing anything (an error after an answer would leave the agent waiting). |

## Main flows

**Starting a session:**
1. `actions.new` opens the profile picker.
2. `trust.check` runs.
3. `session.start` creates the `Chat` and opens it.
4. `Session:connect()` sends `initialize`, then `session/new` with `mcpServers` (our HTTP server, only if the agent supports HTTP MCP) and `_meta`.
5. The session becomes `idle`, and any prompts typed while it was starting are sent from the queue.

**A turn (`Session:run_turn`):**
1. On the first turn, `chat:create_file()` names the buffer, writes the file header (`#+keyword:` lines) and saves. The file name comes from the session's title (see "Renaming").
2. The turn headers (`header.lua`, by default `* You [YYYY-MM-DD Day HH:MM]` and `* <Title> (<model> <effort>) [...]`) are appended and `session/prompt` is sent.
3. While the turn runs, `session/update` notifications are dispatched in `handle_update`:
   - `agent_message_chunk` is appended to the transcript.
   - `tool_call` and `tool_call_update` go to the statusline. Agent text after a tool call starts a new paragraph.
4. When the prompt response comes back, the stop reason is written if it isn't `end_turn`, the file is saved, and the next queued prompt is sent.

**Cancel:** the queue is cleared, `question.cancel(key)` answers every open permission with `cancelled`, and the `session/cancel` notification is sent.

**Resume:** reconnects with `session/load`.
1. The replayed messages are collected in `self.replay`.
2. `apply_replay` appends the turns that come after `self.turns`. `self.turns` is the `turns` field of the file header, updated with every prompt (`Session:set_turns`); prompt headers can't be counted, since `headers.user` can be any text and may change between sessions. Files without the field have default headers, which are counted (`format.turn_pattern`).

So work done in the Claude CLI (`claude --resume <id>`, with the session closed in Neovim) shows up in the file, and nothing is duplicated.

## Keymaps

All keymaps are in `config.lua`.

- **`keymaps`:** global maps, `prefix` (default `<leader>a`) .. key, one per `:AcpAgent` action. `false` disables one, `keymaps = false` all. `add` is also mapped in visual mode. `keymaps.lua` makes them: `plugin/acp_agent.lua` calls `defaults()` at startup (skips keys already mapped, and does nothing if `setup()` already ran, e.g. from init.lua before plugin files are sourced); `setup()` calls `create()`, which deletes the maps it made before and makes the configured ones.
- **`buffer_keymaps`:** maps local to a buffer, in groups:
  - `prompt`: `send`, `cancel`, `history_prev`, `history_next`, `focus_transcript` (`<C-k>`)
  - `transcript`: `cancel`, `close`, `focus_prompt` (`i`, into insert mode), `goto_prompt` (`<C-j>`, stays in normal mode; the counterpart of `focus_transcript`). `<C-j>`/`<C-k>` are the same moves as this setup's global `<C-w>j`/`<C-w>k`; `goto_prompt` also opens the prompt again when it was closed
  - `question`: `confirm`, `cancel`, `toggle`, `other`. Options can always be picked with `1`–`9`.
  - `queue`: `remove`, `edit`, `close`

Each action takes `'x'` (a normal-mode key), `{ 'x', 'y' }` (several normal-mode keys), `{ n = ..., i = ... }` (keys per mode) or `false`. `config.each_key()` expands a spec. `config.hint()` / `config.hint_key()` build the float footers from it, so the hints always match the keys and unmapped actions are left out. In `setup()`, a user value replaces that action's default keys instead of being deep-merged.

History defaults to `<Up>`/`<Down>` in normal mode only. They always cycle; move between lines with `k`/`j`. Going past the newest entry brings the draft back. A history key mapped in insert mode passes through to the completion menu when it is open. Saving the prompt with `:w` always sends it too (see `chat.lua` in "Files").

## Prompt completion

The plugin's own language server, `agent_lsp` (`lsp.lua`), completes `@path` (anywhere) and `/command` (at the start of a line, from the agent's available commands). It runs in-process: its `cmd` is a Lua function, as with the user's `buffer_lsp`. `Chat:start_prompt_lsp()` starts it in every prompt buffer before the `prompt_lsp` servers; `vim.lsp.start()` reuses one client per session folder. `@` and `/` are trigger characters, and the result is always incomplete, so every typed character asks again.

- **`@path`:** first what exists right under the typed path (the folder is listed with `fs_scandir` and filtered by the typed prefix, so `@nvim/` lists that folder, and `@../x`, `@~/x`, `@/abs` and gitignored files still work; matches keep the folder part as typed; like `glob()`, hidden entries only show once a `.` is typed, and `'wildignore'` applies). Never `glob()`: it hands a pattern with a backtick or quote to the shell, so completing a file named ``a`cmd`b`` (made by the agent, or in a cloned repo) ran `cmd` inside Neovim. Then fuzzy matches (`matchfuzzy`) over the session folder's file index, so `@custom_plugins` finds `nvim/lua/partials/custom_plugins/` at any depth. Folders end in `/`. At most 50 items (`max_items`). The fuzzy part is skipped for an empty query and for `/`, `~` or `..` paths.
- **File index:** per session folder, `rg --files --hidden --glob '!.git'` (else `fd`, else a `vim.fs.dir` walk to depth 8), so `.gitignore` is honored, plus every folder above the files. At most 50,000 files: the listing command's output is read as it comes and the command is stopped there, so a huge folder like `~` costs neither time nor memory. Listing never blocks: it starts in the background when the prompt's agent_lsp starts (`M.start`), and until it is in, completions get only what is right under the typed path (the answer is always incomplete, so the next key asks again). Without `rg` or `fd`, the `vim.fs.dir` walk runs in 5 ms slices with `vim.schedule` between them, so keys and redraws go on. The index is built with `string.match` for the folders, not `vim.fs.dirname` (it runs for every file). After 10 s the index is refreshed in the background on the next completion, which still gets the old one. Entries under the typed path take their folder-or-file from the folder listing (`fs_scandir_next`'s type); only links are stat'ed, and only the ones shown.
- **`/command`:** names starting with the query first, then fuzzy matches (`/rev` finds `/code-review`). Descriptions go to `labelDetails.description` (the menu column) and `documentation`.
- **Items:** each has a `textEdit` over the whole token (`@custom_pl` becomes `@nvim/lua/partials/custom_plugins/`) and a `sortText` with the server's rank. Positions are UTF-8 bytes (`positionEncoding`). Neovim's client filters the items again: with `fuzzy` in `completeopt` each item's `filterText` is the typed token, so every item gets the same client score and `sortText` keeps the order. Without `fuzzy` the client only keeps items that start with the typed text (and would insert `filterText` for the others), so `filterText` is left out and only the prefix matches show.

It used to be an `omnifunc` that `buffer_lsp` called. That broke in org prompts: `buffer_lsp` only asks the omnifunc when no other completion server is attached, and `org_lsp` is one. As a server of its own it works next to any others. `<C-x><C-o>` still works, through `vim.lsp.omnifunc`.

**Auto-completion:** `vim.lsp.enable()` never attaches servers to buffers with a `buftype`, and the prompt is `acwrite`. `Chat:start_prompt_lsp()` starts them with `vim.lsp.start()` instead. `Chat.prompt_lsp_names(filetype)` picks them from the `prompt_lsp` option: with `auto` (default), the configs `vim.lsp.get_configs({ enabled = true })` returns whose `filetypes` include the prompt's filetype or that have no `filetypes`, the same ones `vim.lsp.enable()` would attach to a file (not `get_configs({ filetype = … })`, which leaves out configs without `filetypes`); then `include` (configs that need not be enabled); never `exclude`. A started config must still serve the filetype, so an included `org_lsp` stays out of markdown prompts. A `root_dir` function is replaced by the session folder. A plain list given as `prompt_lsp` is taken as `include` (the option used to be one). The user's config excludes `filepaths_ls`: it stops a path at `@`, so after `@~/…` or `@/…` it only repeated `agent_lsp`'s items without the `@`. With `org_lsp` enabled, it highlights and conceals the prompt's markup as in the transcript (without it the prompt had no org highlighting at all, since nothing else attaches to a buffer with a `buftype`). It works on the prompt's `agent://prompt/<key>` name. The user's `LspAttach` handler then installs the auto-trigger. The result: buffer words (the transcript included), `@files` and `/commands`. `:checkhealth acp_agent` lists the servers per prompt filetype.

## Window layout

The chat opens in a tab: the transcript window, and the prompt in a split below it. `Chat:take_window()` decides where the transcript goes:

- **Current window shows another chat:** that chat gives up its window (`release_window`) and its prompt is closed.
- **Current window shows a real file or a terminal:** the chat opens in a new tab (`created_tab = true`).
- **Anything else** (empty buffer, help, quickfix, ...): the chat takes over the current window and remembers the buffer it replaced (`previous_buf`).

The prompt (`Chat:open_prompt`) is a normal split (`nvim_open_win` with `split = 'below'`), `prompt_height` rows high, with `winfixheight` so `<C-w>=` and resizes keep its height. It has no winbar; the transcript has the session file name as its winbar.

- **Global statusline** (only with `global_statusline = true`; by default `'laststatus'` is never touched and the autocommands below aren't created): a tab that shows a chat (a normal window with a transcript or prompt buffer, `b:agent_session`) gets `'laststatus'` 3, so the transcript and the prompt share one statusline at the bottom instead of a statusline between them. Any other tab gets the user's value back (it is kept in `saved_laststatus` while a chat tab is current). `update_laststatus()` runs on `TabEnter`, `WinEnter` and `BufWinEnter` right away, so a tab is drawn with its own value, and on `WinClosed` and `BufWinLeave` scheduled, once the window or buffer is gone. `WinEnter`/`BufWinEnter` are skipped while switching tabs (the current tab is not yet the one of the last `TabEnter`): Neovim fires `WinEnter` before it fits the new tab's layout to `'laststatus'`, and changing the option then moves that tab's windows by one row per switch (the global statusline's row is added or taken a second time), until a statusline is drawn below the screen and Neovim aborts (`grid_put_linebuf` assertion). `TabEnter` comes after the layout fits. `Chat:open()` and `Chat:close()` call it too. The autocommands are created when the first chat opens (`track_laststatus`).
- **Lifecycle:** the prompt closes (`Chat:close_prompt`, the draft stays in the prompt buffer) when the transcript window closes or shows another buffer (`WinClosed`, `BufWinLeave`, scheduled: the layout can't change inside those events, and the check is `not Chat:is_open()`), and before `:q` in the transcript (`QuitPre`), so `:q` closes the tab (or Neovim) instead of leaving the prompt behind. When the prompt is the last window it can't be closed and gets an empty buffer instead. `:q` in the prompt closes only the prompt; `i` or `<C-j>` in the transcript (`Chat:open()`) opens it again. `Chat:prompt_is_open()` also checks that the prompt window still shows the prompt buffer.
- **Following (like `tail -f`):** `Session:send()` ends with `Chat:show_end()`, which moves the transcript's cursor to the last line (`scroll_to_end`), for a queued prompt too, and sets `chat.follow`. Opening the chat does the same. While `follow` is set, every transcript change (`Chat:modify` → `keep_following`) moves the cursor to the last line again (`nvim_win_set_cursor` scrolls a window that isn't current too): streamed text, tool output, the plan, the turn's end. Visual mode in the transcript window is the exception, so a selection doesn't move. Moving or scrolling away from the end stops following: `CursorMoved` (motions in the transcript) and `WinScrolled` (pattern = the transcript window, so `<C-y>` and the mouse wheel count too, also with focus in the prompt; Neovim moves the cursor off the last line when it scrolls out of view) set `follow` to whether the cursor is on the last line. `G` follows again, and so does the next prompt sent.
- **Focus:** `i` in the transcript goes to the prompt (insert mode), `<C-j>` too (normal mode); `<C-k>` in the prompt goes back.
- `Chat:is_open()` is true only while the window still shows the transcript buffer.
- `Chat:close()` closes the tab when the chat created it. Otherwise it puts `previous_buf` back in the window.
- `Chat:toggle()` hides the chat when it is in the current tab. Otherwise it opens the chat, or jumps to the tab it is in.

Until 2026-12 the prompt was a float over the bottom rows of the transcript window (with blank virtual lines as padding, `scrolloff` capped and the scrolling math to keep the last line above it), and a second layout showed the chat in one big float shared by all sessions. Both are gone: a split and the global statusline give the same look with none of that.

## Plans

In plan mode Claude writes its plan to `<CLAUDE_CONFIG_DIR>/plans/<slug>.md` and then calls `ExitPlanMode`. That file belongs to the Claude CLI; we can't stop it from being written. Claude Code adds the file's content to the tool input, and the adapter passes the input on as `toolCall.rawInput`, so the plan arrives as `rawInput.plan` (we don't advertise AIR's `planFile` capability, which would send only `planFilePath`).

That isn't always so. The model sometimes skips the plan file and writes the plan as its reply instead. The file then doesn't exist, and `ExitPlanMode` comes with an empty input (`{}`, shown as `vim.empty_dict()` before this was handled). Seen with adapter 0.113.0: three approvals in one session, all with empty input; the first came before any plan text. So `permission.lua` recognizes a plan request by `rawInput.plan`, the tool `name` (`ExitPlanMode`, sent to non-AIR clients) or the title (`Approve Plan`, `Ready to code?`), and picks the plan to show (`plan_for`):

1. `rawInput.plan`, when it isn't empty.
2. The agent's text since the prompt or the previous plan approval, `session.reply_text`. `run_turn` resets it, and `agent_message_chunk` text is added to it (not during a replay). Every plan approval resets it too, so the next one shows only text written after it.
3. The latest plan, `session.last_plan` (markdown), when the request brings no new text, e.g. a repeat right after "keep planning". A resumed session doesn't have it in memory, so the plan block at the top of the transcript is read back (`transcript_plan`: without its header, in org, with filetype `org`).
4. Otherwise the float says the agent sent no plan.

Only a new plan (1 or 2) is written to the top of the transcript; showing the latest plan again doesn't add a revision. For any other request with an empty input, the float shows no context at all instead of `vim.empty_dict()`.

The plan is shown in two places:

- **The approval float.** It shows the plan, with the options (approve, keep planning, …) under it. This is where you read the plan and decide.
- **The top of the session file**, right after the file header, as the session's one plan (like the Claude CLI has one plan file per session).

When the approval request arrives, `permission.ask`:

1. If the plan is new, writes it at the top of the transcript (`Chat:set_top_plan`, block from `format.plan_block`). The first plan is inserted there. A revised plan (after "keep planning", or a later plan in the same session) replaces that block. The header keeps the first time and adds the revision number and time: `* Plan [2026-11-27 Fri 15:31] · revision 2 [2026-11-27 Fri 15:40]`. `Chat:top_plan_line()` finds it by checking only the line after the file header plus one blank line (`Chat:frontmatter_end()`, `format.plan_header`). The transcript window only scrolls if it follows the end.
2. Saves the file and opens the question float with the whole plan as context: the agent's markdown, tables aligned (`markdown.convert`), filetype `markdown`, up to `float.plan_max_size` (80%) of the editor. Every approval shows the full plan.
3. After the answer, writes the decision as its own block in the conversation.

```org
#+title: ...
#+startup: showeverything

* Plan [2026-11-27 Fri 15:31] · revision 2 [2026-11-27 Fri 15:40]
** Plan title
1. step

* You [2026-11-27 Fri 15:30]
...
#+begin_quote
*No, keep planning* · Ready to code? (plan at the top)
#+end_quote
```

The plan is a `* Plan` heading with the plan converted below it (its headings become level 2 and deeper, so they stay under it); the block ends at the next top-level heading (`format.plan_length`). Decision lines stay in the conversation, with `(plan at the top)` added when the transcript has a plan.

`:AcpAgent plan` (`<leader>as`) calls `Chat:jump_to_plan()`. It opens the chat if needed, focuses the transcript and puts the plan (`Chat:top_plan_line()`) at the top of the window. Only that fixed spot is checked, so plan-like text elsewhere in the transcript (e.g. quoted in a reply) is never mistaken for it. Plans approved in the native CLI aren't in the transcript: the transcript takes only message chunks from the `session/load` replay, and the plan is written by `permission.ask`.

## Session files

Each profile has its own folder for session files (`config.session_dir(name)`):

- By default: `<dir>/<profile name>`, where `dir` defaults to `stdpath('data')/acp-agent/sessions`. Other files in those folders (plans, notes) are skipped by resume: only files with a session header are listed.
- A profile can set its own `dir` (e.g. `agents = { ['claude-work'] = { dir = '~/work/agent-sessions' } }`), and `dir` itself is configurable.
- `chat:create_file()` creates new files in the profile's folder, as `.md` or `.org` files (the session's format).

## Resuming

`:AcpAgent resume`:

1. If the current buffer is a session file, that session is resumed right away.

A session file is only text, so its header is checked before it is used. `session_id` must match `^%w[%w_.:-]*$`, since it is handed to the agent (and was once a `claude --resume <id>` argument, where a value like `--dangerously-skip-permissions` would be read as a flag). `cwd` must be an absolute path; it is normalized and still goes through the trust check.

2. Otherwise a picker lists the session files from the profile folders, newest first by file name, since names start with the date. Only `.org` files with a session header (`session_id`) are listed: plans, a `README.md` and old markdown (`.md`) sessions are skipped. The list always has every profile's files, also from a chat (an earlier version showed only the chat's profile there). Each entry is `<profile label>  <title>  <file name>` (`align()` pads every column but the last). The title is the header's `title`; older files without one show the name part of the file name with spaces (`title_from_file`). Titles longer than 50 characters are cut with `…` (`picker_title`). The file name stays in the text, so the picker matches it too.

The list goes through `picker.select` (see Pickers below) with `preview = { file }`. Each item is an `agent.ResumeItem` (`file`, `name`, `agent`, `label`, `workdir`, `created`, `text`). The session's project folder is `workdir`, not `cwd`, on purpose: Snacks resolves a path as `item.cwd .. '/' .. item.file`, so a `cwd` field broke the preview (the Snacks backend passes only plain `text`/`idx`/`file`/`buf` entries now, but a custom picker may hand items to Snacks itself).

## Switching sessions

`:AcpAgent sessions` (`<leader>af`) picks one of the running sessions and shows it with `session.focus()`, which also makes it the last used one. The list comes from `session.list()`, last used first. Each entry is `<profile label>  <title>  <status>  <file name>`, with the columns padded (`align()`), `●` before the current session's title, the title from `Chat:title()` (`new session` before the first prompt without a name, nothing in the file column then), and `Working`, `Starting`, `Waiting for you`, `Idle` or `Stopped` as status.

The list goes through `picker.select` with `preview = { file, buf }`. Each item is an `agent.SessionItem`: `key` (the session key), `buf` (the transcript buffer), `file` (nil before the first prompt) and `text`. Both Snacks and fzf-lua preview a loaded `buf` directly, so a session without a file previews too. Items hold the key, not the session: Snacks deep-copies items, and a session holds userdata (the process handle), which made the copy fail.

### Pickers

`picker.lua` has `select(items, opts, on_choice)`, used for every list (profile, resume, sessions, history, mode/model/effort, config options); `opts` is `{ prompt, kind, format_item?, preview? }`, where `preview(item)` returns `{ file?, buf? }`. The `picker` option picks the backend:

- `vim_ui_select`: `vim.ui.select` with `format_item` (default: `item.text`, else `tostring`).
- `snacks_picker`: `Snacks.picker.pick` with plain entries (`text`, `idx`, `file`, `buf`) mapped back to the item by `idx`, `preview = 'file'` when an entry has something to preview, else the `select` layout. `confirm` records the choice *before* `picker:close()`, because closing runs `on_close`, which finishes with nil (the order was the other way first, and every choice came back nil). Cancel calls `on_choice(nil)`.
- `fzf_lua`: `fzf_exec` with lines `<idx>\t<text>` and `--with-nth=2..`, so only the text shows and the choice maps back by index. The previewer extends `buffer_or_file` with a `parse_entry` that returns `{ bufnr, path, tick }` for a loaded buffer and the base `parse_entry(file)` for a file. Cancel doesn't call `on_choice`.
- `custom`: `custom_picker(entries, { prompt, kind }, on_choice)`, entries `{ text, idx, value, file?, buf? }`.

When `require('snacks')` (with `.picker`) or `require('fzf-lua')` fails, `warn_once` shows one warning per backend and `vim.ui.select` is used. `config.validate` checks the name against `picker.backends` and that `custom_picker` is a function with `'custom'`.

## Desktop notifications

`notify.lua` sends a `notify-send` notification when the agent needs you:

- **Question:** sent from `question.ask`, so it covers permissions, plan approval, `ask_user` and the trust prompt. The title is `<Profile>: <question title>`, e.g. `Claude Work: Ready to code?`, and the body is the first line of the context. The profile comes from the question's session (`spec.owner`), or from `spec.profile` for the trust prompt, which runs before a session exists.
- **Turn end:** sent when a `session/prompt` response arrives, unless the turn was cancelled or more prompts are queued. The title is `<Profile> finished`, e.g. `Claude Work finished`. On errors the body is the error message.
- Profile names are shown in Title Case by `notify.profile_title()`: `claude-work` → `Claude Work`. `config.profile(name)` sets `profile.name`, so code that only has the profile table can still name it.

The options are in `config.lua` under `notify` (`cmd`, `only_unfocused`, `question`, `turn_end`); `notify = false` turns them all off. Focus tracking depends on the terminal sending focus events. kitty does; inside tmux it also needs `set -g focus-events on`. If focus events never arrive, Neovim counts as focused and nothing is sent.

## Statusline

Chat windows (any buffer with `b:agent_session`: the transcript and the prompt) can use a statusline of their own, built from the public API (`statusline_parts()`, `session_cwd()`, `winbar()`), or the ready-made `statusline()`. With `global_statusline` a chat tab has one statusline (`laststatus=3`, see "Window layout"), drawn for the focused window, so it is the agent statusline whether the transcript or the prompt has the focus. The author's statusline has these sections:

mode │ git branch of the session's folder │ **info** │ **usage** │ **progress** … workspace name │ line:col

The session file name is in the transcript window's **winbar** instead (`M.winbar()`, `new session` before the first prompt). The winbar is set window-local for the transcript buffer (`vim.wo[win][0]`, like `:setlocal`) in `Chat:open`, so no other window or buffer gets it (not the prompt, not other tabs), including the same window after it switches buffers.

- There's no filetype, no modified/read-only markers, and no full path.
- Like the normal statusline, the leftmost section (mode, `section_a`) has `no_before` and the rightmost (line:col) has `no_after`, so there is no slant at the edges.
- The branch is read with `git -C <session cwd> branch --show-current`, asynchronously and cached for 5 seconds (`folder_branch`). Gitsigns can't be used: it follows the buffer, and the transcript file is outside the repo.
- The workspace name is the same `statusline.cwd_folder` (`get_workspace_name()`) as in the normal statusline. The session's `cwd` (`M.session_cwd()`) is only used for the branch.
- Other windows use the normal statusline, which has no agent sections.

The three agent parts come from `statusline.parts()` (`statusline.lua`), through `M.statusline_parts()`:

1. **info:** profile · model · effort · mode · `󰒲 N queued`. The mode is always shown, by its display name from the option (`Session:option_label()`): `Manual` for `default`, `Auto`, `Accept edits`, `Plan`, `Bypass permissions`. The queue count appears only while prompts are waiting.
2. **usage:** context and rate limits (see below).
3. **progress:** spinner + activity, then todo plan progress `done/total`. Empty when idle.

Empty parts are not drawn. The line:col section is the focused window's: the prompt's while you type.

The usage part is `statusline.usage()` (`context()` and `limits()`, from `Session:context_usage()` and `Session:rate_limits()`), which uses the same figures as the CLI statusline script (`~/.claude/statusline.sh`): `ctx 20k (2%) · 5h 57% (2h13m) · wk 12%`. The time in parentheses is how long until the 5h window resets (`resetsAt` minus now). It is computed on every statusline redraw, so it stays current without new data. Parts without data are left out.

- **Context:** `usage_update.used` / `size`.
- **5h and weekly:** the adapter adds `_meta["_claude/rateLimit"]` (the SDK's `SDKRateLimitInfo`) to a `usage_update` whenever the CLI gets a `rate_limit_event`. It has `unifiedWindows.five_hour` and `unifiedWindows.seven_day`, each with `utilization` (a 0–1 fraction) and `resetsAt` (unix seconds). Older payloads without `unifiedWindows` give one window, in `rateLimitType` and `utilization`. Other `usage_update`s leave the field out, so the windows are kept per profile in `usage.lua`. Limits belong to the account, so every session of the profile shares them.
- The adapter sends `usage_update` only during a turn, never on `session/load` or resume. So `usage.lua` stores the last values: a resumed session gets its context from there in `M.start`, and every session shows its profile's last known limits. Without that, nothing would show until the first prompt. A window past its `resetsAt` is hidden until fresh data arrives. Context restored this way can be stale if the session was continued in the native CLI.
- Seen with adapter 0.113.0: once per turn, near the start.

The model name comes from `Session:model_name()`. For Claude's `default` model the option's value is just `default`, so the name is taken from its description: `Opus 5.5`. Older adapters wrote descriptions like `Sonnet 4.6 · Best for everyday tasks`; only the part before ` · ` is used. Any other model shows its option name.

## Renaming

Every session has a human-readable name, the `title` field of the file header, and the file name follows it: `YYYY-MM-DD-HHMM-<slug of the title>.org`.

- **Starting:** when `:AcpAgent new` (or `:AcpAgent` without a session) asks for the profile, it then asks for the name (`vim.ui.input`). An empty answer makes the name from the first prompt; `<Esc>` doesn't start the session. `:AcpAgent new <profile>` and `default_agent` don't ask. `session.start({ title })` passes the name to `Chat:rename()`, which keeps it in `chat.pending_title` until the file exists.
- **No name given:** `create_file()` takes the first non-empty line of the first prompt, whitespace collapsed, cut at 60 characters (with `…`).
- **The file:** `create_file()` writes `title` as the first header field and names the file from its slug (`slugify`: lowercase, runs of other characters → `-`, at most 40 characters).

`:AcpAgent rename [name]` (`<leader>aR`) calls `Chat:rename()`. Without a name it asks, with the current title as the default (for older files without a `title`, the name part of the file name with spaces). The title is set in the header (`Chat:set_metadata` → `format.metadata_set`, which replaces the field or adds it as the first line; the plan block below the header is still found, since `frontmatter_end()` is read fresh). The file name follows: the `YYYY-MM-DD-HHMM-` prefix and the extension stay, because resume sorts by file name, and only the slug changes. A title with the same slug only changes the header. LSP clients don't follow a buffer rename, so `reattach_lsp()` detaches them and runs the `nvim.lsp.enable` `FileType` autocommands again (also after `create_file()` names the buffer); that's what attaches org-lsp to a new org transcript. The file is saved, moved with `fs_rename`, and the buffer is renamed; the leftover buffer with the old name is deleted. It refuses to overwrite an existing file. All words after an action form one argument (`:AcpAgent rename two words`).

## Transcript format

The transcript is loaded with `'modeline'` off (globally for the `bufload`, then buffer-local): it is mostly the agent's text, which could end in a `vim: set …:` line.


The rest of the code relies on this layout, shown here for org (`format/org.lua`; markdown has the same parts, see "Formats"):

```org
#+title: Fix resize of floats    (the session's name; the file name follows it)
#+agent: claude                  (profile name; resume uses it to pick the account)
#+session_id: <uuid>
#+cwd: /path
#+created: 2026-11-27T15:30:07
#+turns: 1                       (prompts in the file; resume uses it)
#+startup: showeverything

* Plan [2026-11-27 Fri 15:31] · revision 2 [2026-11-27 Fri 15:40]    (only when a plan was proposed; see "Plans")
** Plan title
1. step

* You [2026-11-27 Fri 15:30]

prompt text (written in org: the prompt buffer is org too)

* Claude (Opus 5.6 Medium) [2026-11-27 Fri 15:30]

reply text, converted from markdown

#+begin_quote
*Yes, and manually approve edits* · Ready to code?
#+end_quote

/(cancelled)/
```

- `chat:append_block(text)` removes trailing empty lines, then adds a blank line, the text, a blank line, and an empty line. Streamed text goes into that final empty line.
- `chat:append_text(text)` adds text at the end. It is collected and written by `Chat:flush_text()` at most every 50 ms; `Chat:modify()` and `Chat:save()` flush it first, so the order of writes is kept. Every buffer change costs work (it was a treesitter reparse with markdown transcripts), and chunks come in bursts: per-chunk writes lagged input by ~45 ms on average (worst ~0.8 s) at 100 chunks/s; batched it was ~1.5 ms (worst ~26 ms).
- All transcript changes go through `chat:modify(fn)`. It turns `modifiable` on for the change, refreshes the spinner, and keeps the chat window at the end while it follows (`keep_following`).
- Streaming goes through `chat.stream`: the format's converter (`format.converter()`), the raw text of the line not finished yet, and how many buffer lines its conversion takes at the end. Finished lines are converted once (`:line`), the unfinished one is redone on every flush (`:preview`, which leaves the converter's state alone). `Chat:finish_stream()` converts the last line for good and closes open blocks (`:finish`); `append_block` calls it first, and so does the end of a turn.
- The text of the turn headers comes from `header.lua`: the `headers` option's templates, else the format's `headers`.
- Turns copied from the Claude CLI on resume use `* You (native)` / `* Claude (native)`. `apply_replay` collects each message's chunks in a list and joins them once (appending to a string copied it every time: quadratic in a long reply).

## Tables

The agent writes markdown tables with cells as wide as their text. The transcript (org) and the plan approval float (markdown, `markdown.convert`) show them aligned, as Org and markdown formatters do: every cell of a column padded to the widest, so the `|` line up (`format/table.lua`, `M.format(rows, { prefix, style, cell })`).

- **While streaming:** the org converter (`format/md_to_org.lua`) collects the rows of a table (lines from a `|`, after the indent and `>` markers) and write them once the table ends: at the first other line, or at `:finish()`. Until then `:preview()` shows the finished rows aligned, and the row still arriving laid out like them (`tables.format_row(row, layout)`, with the `layout` that `tables.format` returns): each cell that has its closing `|` is padded to its column, the cell still being written is shown as it is so far (`took_row` tells that `:line()` took the arriving line into the table, so `preview` takes it back out). A finished row then only moves when it is wider than its column, which can't be known earlier. Before, the arriving row was aligned with the rest, and the table shifted with every chunk as its cells grew and as half-written markup (`**b` before its closing `**`) counted as text: 21 shifts in 95 updates for a 6-row table. Then it was shown raw until its line ended, which made every row reformat once when it was finished. Measured on two tables: rows reformatting as they finish 4 → 1 and 2–5 → 1–2.
- **Streaming cost:** the converters keep a table in a `tables.builder()`: each finished row is split, converted and measured once, the column widths and number counts are updated as rows come, and the aligned lines are reused while the layout (widths, alignment) stays; `M.format()` is a builder fed all rows. `:preview()` makes a shallow copy of the converter and calls `:line(l, true)`, which only notes an arriving row (`arriving`) instead of adding it, so nothing that grows is copied (it was a `vim.deepcopy` of all rows, on every 50 ms flush). While a table streams, past 100 rows (`max_realign_rows`) a wider column no longer pads the rows above again; they are aligned once when the table ends (`render(false)`). And `Chat:flush_text()` writes only the lines that changed since the last preview, not the whole table. Streaming a 1,000-row table with 4 previews per row: markdown 5.8 s → 31 ms, org 17 s → 51 ms. The markdown converter's `set_style()` measures a table being received again when the transcript switches to syntax highlighting.
- **Only real tables:** rows without a delimiter row (`|---|`) under the first one are written as they came. Lines in code blocks are never touched.
- **Widths:** org tables are measured as org-lsp's own aligner (`shown_width` in its `org-core/src/format.rs`) measures them: a link as its description (or target), `\vert{}` as `|`, and emphasis markers counted, also when org-lsp hides them (`org_hide_emphasis_markers`), whatever `'conceallevel'` is. So aligning a transcript table again in org-lsp changes nothing, and the plugin needs none of org-lsp's settings. An earlier version followed `org_hide_emphasis_markers` (first as a plugin option, then read from org-lsp's settings): tables looked aligned with hidden markers, but org-lsp re-aligned them differently on the next TAB. Markdown widths are what the window shows: with `'conceallevel'` set, markup is hidden, so it isn't counted: emphasis and code markers, link brackets and URLs, the `\` of escapes and the common entities (as in Neovim's `markdown_inline` highlights query); with `markdown.highlight = 'syntax'` only emphasis markers (Vim's `concealends`). Display widths come from `strdisplaywidth`, so wide characters count double.
- **Cells:** split at unescaped `|`. In org each cell is converted on its own (so emphasis can't run across a `|`), and an escaped `\|` becomes `\vert{}`, as org has no escape for it.
- **Alignment:** markdown keeps the delimiter row's (`:--`, `:-:`, `--:`), and the delimiter row is rewritten to the column widths. Org aligns as Org does: right when most cells of a column are numbers (`org-table-number-regexp`'s common forms), left otherwise, with a `|---+---|` rule, so aligning the table again in org-lsp changes nothing.
- Checked on screen (pynvim with an attached UI, the real config with org-lsp): bold, links, code, an escaped pipe, underline/strike, wide characters and emoji line up in org and markdown.

## Formats

New sessions use the profile's `format`, else `config.options.format` (`markdown` by default); existing files keep theirs, by extension. `format/init.lua` documents the interface a format module has (headers, file header, plan block, decision and answer blocks, streaming converter) and picks the module: `format.for_profile()` for new sessions, `format.for_file()` by extension for existing ones (nil for anything that isn't `.md` or `.org`), and `format.extensions` for the resume listing. `session.format` is the session's module, used by `chat`, `permission`, `mcp/tools` (ask_user answers) and `session` (headers, asides, native turns).

**Markdown** (`format/markdown.lua`):

- YAML frontmatter (`---` … `---`), `## You · 2026-11-27 15:30` turn headers (older files have only the time), the plan as a quote block (`> **Plan** · <time> · revision N · <time>`) after the frontmatter, decisions and answers as quotes, asides as `_(…)_`.
- The agent's text is written as it comes; only tables are collected and written aligned (see "Tables"). Lines in code blocks are never taken for table rows.
- Highlighting (`markdown.highlight`): `treesitter` starts a highlighter with the markdown highlight query minus its `conceal_lines` directives (`format.highlight`): with them and `'conceallevel'` set, Neovim parses row by row when drawing, which took ~21 s for the first draw of a 17k-line buffer. `syntax` stops tree-sitter (also one a `FileType` autocommand started) and sets `'syntax'` to markdown: Vim's regex syntax, no parse per change. `auto` (default) starts with tree-sitter and switches once to `syntax` when the transcript passes `markdown.max_lines` (5000), checked after every change in `Chat:modify`. The prompt always uses tree-sitter.
- Table widths depend on the mode: tree-sitter hides emphasis and code markers, link targets and escapes; Vim's syntax hides only emphasis markers (and none with `g:markdown_syntax_conceal = 0`). The converter gets the mode (`converter({ highlight })`, style `markdown` or `markdown_syntax`); a switch mid-stream changes the style of the running converter.

**Why tree-sitter gets slow.** A benchmark of the same content as `.md` and `.org` at 2.5k, 10k and 30k lines, opened, scrolled and streamed into for 8 s (a 40-character chunk every 15 ms) with a full config in a real terminal UI, and a 10 ms timer measuring how long the editor was blocked. Org: slowest write 9–13 ms, never blocked over 40 ms while streaming, at every size. Markdown with tree-sitter: slowest write 115 / 175 / 460 ms, blocked 0.3 / 5.4 / 7.5 s of the 8 s. The cost is the markdown_inline injection: one small tree per paragraph, list item and table cell, and every buffer change edits all of them (`nvim_buf_set_lines` alone took 86–226 ms at 30k lines; 0.2 ms without the injection). A combined injection was worse. Vim's regex syntax is fast, but hides less (no hidden code or links). Hence `auto`.

**Org** (`format/org.lua`):

- Timestamps are inactive (`[...]`), with English day names (`os.date('%a')` follows the locale).
- `#+startup: showeverything` keeps org-lsp from opening the transcript folded. `metadata_read` reads every `#+key:` line at the top (keys lowercased), so `startup` is a field too.
- Claude always writes markdown. `format/md_to_org.lua` converts it line by line while it streams: headings one level deeper (`#` → `**`, under the turn heading), fences → `#+begin_src lang` / `#+begin_example`, `>` quotes → `#+begin_quote`, `*`/`+` bullets → `-`, tables → aligned org tables (see "Tables"), `---` → `-----`, `**b**` → `*b*`, `*i*`/`_i_` → `/i/` (only between non-word characters, so `snake_case` and `2*3*4` stay), `~~s~~` → `+s+`, `` `c` `` → `~c~` (`=c=` when it has a `~`), links → `[[url][text]]`. Code, links and URLs are protected from the emphasis rules. Lines in a source block that start with `*` or `#+` get a `,` in front (org's escape). Plans and native replies are converted with `md_to_org.convert(text)`.
- Highlighting: org-lsp is recommended (semantic tokens), in the transcript and, once enabled, in the prompt (`prompt_lsp.auto`). Tables are aligned as org-lsp aligns them (see "Tables").

The question floats stay markdown: they show the agent's own text (see `markdown.lua`).

## Gotchas

- `vim.json.encode({})` produces `[]`. Use `vim.empty_dict()` wherever JSON needs an empty object (MCP capabilities, schemas with no `properties`).
- JSON is decoded with `luanil`, so `null` becomes `nil`. An empty object decodes to `vim.empty_dict()`.
- The `env` option of `vim.system` and `jobstart` adds to the current environment rather than replacing it, unless `clear_env = true`. `jobstart` sets `NVIM` in the child even with `clear_env`.
- In zsh, `claude` is an interactive function that asks which account to use. Running the argv `{ 'claude', ... }` with `jobstart` or `vim.system` runs the binary in `~/.local/bin` instead, which is what we want. The account comes from `CLAUDE_CONFIG_DIR` in the profile's env.
- Agent stderr isn't shown, because the Claude adapter writes debug output there; only its last lines, when the agent exits. Anything the user should see arrives as a notice in the transcript (see the ACP section above).
- **Auto mode:** the "Auto mode is unavailable for your plan" error was seen with adapter 0.36.1 and its old bundled CLI. If it happens again, the CLI's message should arrive as a notice in the transcript. `set_config_option` itself returns success, so the statusline may say `auto` even when the CLI refused it.
- `MCP_TOOL_TIMEOUT` is set to 24h in the Claude profiles because `ask_user` waits for a person.
- Every callback from the agent or the TCP server is wrapped in `vim.schedule`, so handlers can use any API.
- Style: stylua with the repo-root `stylua.toml`. Run `stylua --config-path stylua.toml <files>` from the repo root, because inside `nvim/` stylua doesn't find the config.

## Testing headless

Every end-to-end check was done with headless Neovim and the real agent. The template:

Unit tests of the pure modules (formats, tables, permission rules): `nvim --headless --clean -l tests/run.lua` from the repo root. CI runs them on 0.12 and nightly, with `stylua --check`.

```lua
-- test.lua, run from the repo root:
--   SCRATCH=/some/tmp nvim --headless --clean --cmd 'set rtp^=.' -c 'luafile test.lua' -c 'qa!'
require('acp_agent').setup({ dir = vim.env.SCRATCH .. '/sessions' })
-- Optional: answer every question automatically
require('acp_agent.question').ask = function(spec, cb)
  print('QUESTION', spec.title)
  vim.schedule(function() cb({ index = 1 }) end)
end
local session = require('acp_agent.session')
-- session.start skips the trust check, so point cwd at a scratch dir
local s = session.start({ profile = 'claude', cwd = vim.env.SCRATCH })
vim.wait(30000, function() return s.status == 'idle' or s.status == 'error' end, 200)
s:send('Reply with just: ok')
vim.wait(60000, function() return s.status == 'idle' end, 500)
print(table.concat(vim.api.nvim_buf_get_lines(s.chat.buf, 0, -1, false), '\n'))
s:close()
```

- Headless runs still write prompt history to `<data_dir>/history.json`. Point `XDG_DATA_HOME` at a scratch folder, or delete it afterwards.
- Every real run adds a session to the account's Claude history in `~/.claude/projects`.
- For checks that need a real screen (layout, statusline, scrolling), run Neovim in a pty with a self-driven script that writes its results to a file and quits: `script -qec "stty rows 45 cols 160; nvim -n -i NONE -c 'lua dofile(\"test.lua\")'" /dev/null`. In Claude's sandbox also set `XDG_CACHE_HOME` and `'undodir'` to a scratch folder (the Lua module cache and undo files can't be written there).
- To test the MCP server without an agent, take the port and token from `server.url(1)` / `server.token(1)`, then `curl -X POST <url> -H 'Authorization: Bearer <token>' -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'`.

Already checked this way:
- streaming into the file
- hidden tool calls
- the `ask_user` round trip
- plan approval with the plan as context
- the write permission with a diff
- cancel
- the native handoff round trip (`:AcpAgent native`, since removed)
- resume without duplicates
- `/` completion
- the `<C-s>` and `<C-p>` keymaps
- configured `buffer_keymaps` overrides (replacing, disabling) with matching winbar/footer hints
- normal mode `<Up>`/`<Down>` history cycling from any line, with the draft restored
- the 5h reset countdown in the statusline
- usage persisted across restarts: a resumed session shows its context before any prompt, and a new session shows the profile's limits
- the log (`:AcpAgent log`, since removed) with the real agent: live (prompt, Read and Bash calls with input and output, reply) and rebuilt after a resume, with the buffer matching its lines
- prompt completion: `agent_lsp` giving `@path` and `/command` in org prompts (with `org_lsp` attached), next to `buffer_lsp` buffer words; fuzzy `@path` (`@custom_plugins` at any depth) and `/command` (`/rev` → `/code-review`), `../`, `~/` and absolute paths, and the client keeping every item with `fuzzy` in `completeopt` (only the prefix matches without it)
- the transcript winbar (only that window, gone after `:enew`)
- the tab layout in a real terminal UI (the user's config under a pty, 160×45, `screenstring()` and the window API): the chat in a new tab from a file window, transcript and prompt as two normal windows with the prompt below, 8 rows high and kept at 8 by `<C-w>=`, the winbar only on the transcript, the global statusline on the last row; `laststatus` 3 in the chat tab and 2 in a file tab (`gT`, `:tabnew file`, `:tabclose` back to the chat); following the end while streaming with focus in the prompt, moving up stopping it with the view unchanged by later chunks, `G` following again; `:q` in the prompt (chat stays, `open()` brings it back), `:q` in the transcript (tab closed, no prompt left, `laststatus` back to 2), `<C-w>c` on the transcript, `:e file` in the transcript window, toggle, taking over an empty window and giving it back on close, a second chat taking the first one's window; org_lsp in the transcript and the prompt
- switching between a file tab and a chat tab (headless, `chat.lua` loaded, 10 `tabnext`/`tabprev` round trips, then `:tabclose`): every tab's windows keep ending on the same row; before the `WinEnter` guard they moved one row per switch
- a real `Session` with a dummy agent (`cmd = { 'false' }`): it opens in a new tab with its prompt, fails cleanly, and `:AcpAgent` hides and shows it with `laststatus` switching
- `markdown.convert` giving the same lines as the old markdown session converter on 12 texts, including every markdown session file, and the plan approval float showing the plan with its table aligned while the transcript gets the org plan and decision
- the three statusline parts, `Manual` shown as mode, and the chat statusline (`statusline_agent`) with the transcript or prompt focused, while normal files keep the usual statusline
- the float keys
- the trust prompt; trust per folder and its subfolders with symlinks resolved, the project's Claude config shown (a git root's settings and hook scripts for a subfolder), a changed hook asking again, "No" not starting the session (headless, `question.ask` stubbed, `XDG_DATA_HOME` pointed at a scratch folder)
- the Snacks preview path, the usage text with a real `_claude/rateLimit` payload, `:w` in the prompt sending it, and `:qa` with a draft in the prompt
- per-profile folders: a profile with its own `dir`, new files in the profile folder, and the resume listing across folders sorted by date, skipping non-session files
- rename (before and after the first prompt, no leftover buffer); the `title` header: a given name, one made from the prompt (cut at 60), a rename updating header and file, the same title again (header only), an older org file without `title` that has a plan (title added first, plan still found); `:AcpAgent new` with stubbed pickers: a name, empty (from the prompt), `<Esc>` (no start), `:AcpAgent new claude` (no question); picker lines with stubbed pickers: resume (titled files across profiles, a title over 50 cut, an older file titled from its file name) and sessions (current titled session, unnamed new session without trailing spaces), the queue count in the statusline, and `d`/`<CR>` in the queue float
- plan in the centered float and at the top of the file, a revision replacing it in place, and `jump_to_plan` (with a fake session)
- float sizing: small question, 200-line plan (capped at 50% height), a long wrapped line (capped at 50% width), an 80-column editor (40 wide); resizing with an open question (160×45 → 100×30 → 220×60, attached UI): a question and a 200-line plan follow, and so does the queue float
- resume listing: every profile with the label column, also from inside a chat
- the Snacks and fzf-lua pickers (headless, with `-l`): resume items preview the file, a session without a file previews its buffer, a choice maps back to the item (Snacks via `Snacks.picker.get()[1]:action('confirm')`, fzf-lua by sending keys to the terminal channel), Snacks cancel gives nil
- plan approvals with a stubbed `question.ask`: empty input with no text yet (the "no plan" note), the plan only in the reply, a repeat without new text (same plan, no new revision), a revised reply (revision 2), the plan in `rawInput` (revision 3), a resumed session (plan read back from the transcript), and a non-plan request with empty input (no context)
- following the end, with the old prompt float (pynvim with an attached UI, a fake session `{ key, format, cwd, profile_name, activity }` passed to `Chat.new`, streamed text through `append_text`/`flush_text`): the end kept visible while streaming with focus in the prompt or the transcript; `10k`, `normal! <C-y>` (the user's config maps `<C-y>`) and the mouse wheel (`nvim_input_mouse`, with focus in the prompt and in the transcript) stopping it, with `topline` and the cursor unchanged by later chunks; `G` and `show_end` following again; a smaller transcript window still at the end. Earlier, with a stubbed `client.request`: the end visible after each send, including a queued one. Sending adds to the real prompt history, so the test prompts had to be removed from it afterwards
- notification sending and focus filtering (with `vim.system` stubbed out)
- session grants (stubbed `question.ask`): the grant offered after "Yes" with the reject index still on "No", the next docker command answered without asking, no grant offered and asking again for chained, piped, substituted, redirected, backgrounded, multi-line and unsandboxed docker commands, other programs and `dockerx`, asking again once the grants are dropped, and the transcript lines

Not checked:
- the tab layout with a real agent session (only fake and dummy-agent sessions so far)
- real desktop notifications with a running agent

## Agent environment

The agent and every command it runs would otherwise inherit Neovim's whole environment. That includes API keys, `SSH_AUTH_SOCK` (your ssh key: push to any repo, log in to any server), and `NVIM`: the address of this Neovim's socket (Neovim sets it in every child process). With it, `nvim --server $NVIM --remote-send …` drives the editor, so the agent could answer its own permission prompts, switch itself to `bypassPermissions` or run Lua, without any permission check.

So the agent starts with only what it can't work without, and asks for anything else:

- **`env_keep`:** `config.agent_env(profile)` keeps only these names from Neovim's environment (`vim.fn.environ()`), an allow-list of whole-name Lua patterns: `PATH`, `HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, `TZ`, `LANG`, `LANGUAGE`, `LC_*`, `TERM`, `TERMINFO`, `COLORTERM` and the `XDG_*` folders. Then the profile's `env` is added. A list given in `setup()` replaces the default.
- **`request_env(names, reason)`:** the MCP tool for anything else (`SSH_AUTH_SOCK` for git over ssh, `WAYLAND_DISPLAY`, `DBUS_SESSION_BUS_ADDRESS`, an API key). It always asks the user ("Environment request": yes for this turn / yes until the session stops / no), in every mode, auto and bypass included: the prompt is in the tool, not in Claude's permission check, which is why the tool is in `allowedTools` (no second prompt). Names not set in Neovim are reported without asking; `NVIM` is never handed out. The decision is written to the transcript and the log.
- **Values stay out of the tool's answer, not out of the agent's reach:** a grant writes the values to a file only the user can read (`envgrant.lua`), and the tool returns only its path. The agent runs `. <file> && <command>`, so the values don't pass through its context, Claude's session logs or the transcript on the way. But the agent runs commands as the user: it *can* `cat` the file or `echo $TOKEN`, and only the tool description and the system prompt tell it not to. Nothing enforces that, so a grant hands the value to the agent; grant only what you would give it. Turn grants end with the turn, session grants when the session stops or fails, and the file goes with them; files left by a killed Neovim are removed when the next session starts (`clean_stale`).
- **System prompt:** `profiles.claude()` appends a hint (`append_system_prompt`) that the environment is minimal and that `request_env` is the way to get more.
- `acp.lua` spawns with `clear_env = true`, so `agent_env` is the whole environment.
- **`~/.zshrc`:** Claude's Bash tool runs commands with a snapshot of the user's shell, so whatever `.zshrc` exports comes back in them (seen: `EDITOR`, `BAT_THEME`, `KEYTIMEOUT`, the `fnm env` setup, so node works without `FNM_*` in `env_keep`). So keep secrets out of what `.zshrc` exports, or load them only when `$CLAUDECODE` isn't set (Claude sets it in its shells).
- **Limits:** this keeps honest use behind a question; it doesn't stop a determined agent. Sockets are at guessable paths (Neovim's in `$XDG_RUNTIME_DIR`, `/run/user/<uid>/bus`, `/run/user/<uid>/wayland-1`, an ssh agent's socket), and secret files can be read. Only a sandbox that blocks Unix sockets and those reads closes that (see "Claude permissions").

## Trust

Before a session starts, `trust.check` asks whether the folder is trusted ("Trust this folder?"). A trusted project's Claude config runs with your rights: hooks, MCP servers, and settings that can loosen permissions. So:

- **The question shows that config:** `.claude/settings.json`, `.claude/settings.local.json`, `.mcp.json` and every file under `.claude/hooks/`, of the session folder and of its git repository's root when that is another folder (`trust.project_config`). Each file in full, every line, in a fence longer than any backtick run in it. With `must_read`, so "Yes" only works once the end was in view: what is trusted is what was shown. Files that couldn't be shown (see below) get a bold warning at the top of the question. Without any config it says so.
- **Scripts the config names are part of it:** a hook usually runs a script elsewhere in the project (`"$CLAUDE_PROJECT_DIR"/scripts/lint.sh`), an MCP server a file of it (`node ./server.js`), and editing that script changes what runs as much as editing the settings. So every string in the three config files (any field, not only known command fields, so new helper fields count too) is split into words at whitespace, shell operators and `=`, with quotes taken off and `$CLAUDE_PROJECT_DIR` / `${CLAUDE_PROJECT_DIR}` replaced by the config's root. A word that names a regular file inside the session folder or the git root (relative words tried from both; symlinks resolved; `~` and URLs skipped) is shown and fingerprinted like a hook, marked "named in the config". Only one level: what those scripts run in turn (another script, `npm run …`) isn't followed.
- **The project chooses these files, so reading them can't hang or flood Neovim** (`read_project_file`): only regular files are read (`fs_stat`, then opened with `O_NONBLOCK` and checked again with `fs_fstat`, so a file swapped for a pipe in between can't block either). A named pipe would make `open()` wait for a writer, with Neovim stuck beyond SIGTERM, and a link to `/dev/zero` would never end. Anything else (pipe, socket, device, a link to a folder) shows as a `(not shown: …)` note. At most 1 MiB of a file and 4 MiB of all of them together are read (paths sorted first, so the same files get the budget each time). A file past that shows as a note with its size and is fingerprinted by size, modification time and inode instead of its content.
- **The folder and its subfolders, as in Claude:** `trust.key` normalizes and resolves symlinks. A session folder is covered by itself or the nearest folder above it in the trust list (`trust.covering`), so trusting `app` also trusts `app/packages/api`; folders above a trusted one are not. For a covered subfolder, the config that is shown, fingerprinted and asked about again is the trusted folder's (its own and its git root's); a subfolder's own `.claude/` isn't asked about separately, as Claude doesn't. When that config changed, the question is about the trusted folder and the new answer is stored for it. The folders Claude itself trusts (`.claude.json`) don't count. A link named like a trusted folder is checked as the folder it points to.
- **Trust is for the config you saw:** `trusted.json` (in `data_dir`) stores `[folder] = { config = <sha256 of the paths and contents of the config files, hooks and named scripts>, trusted_at }`, the fingerprint of what the question showed. When the config changes (a `git pull` adds a hook, a file is edited or removed), the next session asks again: "Claude config changed: trust it?". Entries of the older format (`true`) don't count.
- **`:AcpAgent trust`** asks the same question for the current folder (nothing to ask when a folder above already covers it); **`:AcpAgent untrust`** removes it, and in a subfolder that is trusted through a folder above, says which one to untrust instead.
- The agent can't make itself trusted: `trusted.json` is denied to Claude's file tools (see "Claude permissions"); a shell command writing it asks like any other.

The cost is one question the first time an agent starts in a folder, and one when its Claude config changes.

## Claude permissions

Permissions are set in each account's `settings.json` (`~/.claude/`, `~/.claude-work/`), not in the plugin. The adapter loads user, project and local settings like the CLI, so `:AcpAgent` sessions and `claude` in a terminal behave the same.

- **Permission modes:** Manual asks for every command and edit that isn't read-only; auto mode leaves it to Claude's classifier; bypass asks for nothing. The plugin shows the questions as floats (`permission.lua`).
- **`permissions.deny`, kept:**
  - Claude's own config: `Edit`/`Write` of both accounts' `settings.json`, `.claude.json`, `.credentials.json`, `statusline.sh`, and `~/.claude.json`.
  - Project Claude config: `Edit`/`Write` of `**/.claude/settings.json`, `**/.claude/settings.local.json`, `**/.claude/hooks/**` and `**/.mcp.json` (hooks and MCP servers are code Claude runs).
  - `Read` of secrets: ssh keys, both `.credentials.json` and other credential files.
  - The plugin's `data_dir`, `~/.local/share/nvim/acp-agent` by default (trust list, history): no `Read`, no `Edit`/`Write` of `trusted.json`.
  - Accounts apart: the personal account has `Read`/`Edit` deny rules for the work projects folder, `~/.claude-work` and `~/code/agents/claude-work`. The work account may only use the work projects folder (and its own `~/.claude-work`, where Claude keeps large command outputs it reads back): a deny rule always wins over an allow rule, so "only this folder" can't be written as rules. Instead a `PreToolUse` hook in its `settings.json` (an inline `python3 -c` script) checks every Read, Edit, Write, MultiEdit, NotebookEdit, Glob, Grep and LS call: `file_path`/`notebook_path`/`path` (or the session folder when none is given) and an absolute Glob pattern, resolved with `realpath` (so `..` and symlinks don't get out), and blocks anything outside with exit code 2. Shell commands aren't checked, by choice: the work account runs commands like stock Claude Code.
- **Deny rules only cover Claude's file tools** (Read, Edit, Write). A shell command (`cat ~/.ssh/…`) isn't stopped by them; it goes through the permission check like any command (asks in Manual mode, the classifier in auto mode).
- **Neovim's socket:** the agent's environment has no `NVIM` (see "Agent environment"), but the socket file in `/run/user/<uid>/` can be found. In auto or bypass mode an agent could connect to it with `nvim --server` and drive the editor, its permission floats included. In Manual mode that command asks like any other.
- **docker** asks like any command. The permission float offers "Yes, for this session: docker commands" (see `permission.lua` in "Files"), never a permanent rule: docker can mount any folder.
- `permission.lua` still marks a request with `rawInput.dangerouslyDisableSandbox` as ` (unsandboxed)`. Requests only carry it with the sandbox on.

Notes from running with Claude's sandbox on (bubblewrap: writes limited to the project, `/tmp` and package caches; network through a proxy with GitHub and npm allowed; Unix sockets blocked, which kept the agent away from `nvim --server`; each account unable to read the other's folders; `docker` in `excludedCommands`). Two things learned there, for if it comes back: an excluded command only runs outside the sandbox when the whole command is that program (`docker ps 2>&1` reached the daemon, `docker ps | head` and `docker ps; echo` ran sandboxed and failed on the socket, after which the agent retried with `dangerouslyDisableSandbox`); and inside the sandbox, protected paths that don't exist show up in the project as placeholder character devices (`git status` lists `.bashrc`, `.mcp.json`, `.claude/…` as untracked).

## MCP server limits

`mcp/server.lua` listens on localhost, where any process can connect. Before the token is checked, a client must not be able to hang Neovim or make it hold much data. An earlier version parsed the whole request first; a negative `Content-Length` made `buffer:sub()` count from the end, and the parse loop never ended.

- The token is checked as soon as the headers are in, before any body is read. It must be the token of the session in the path (`/mcp/<key>`). A wrong or missing token, another session's token or an unknown session gets `401` and the connection is closed.
- Headers: at most 16 KB (`431`). The request line must be `<METHOD> /<path> HTTP/1.x` (`400`).
- Body: `Content-Length` must be plain digits (`400`, also for negative or hex values), at most 16 MB (`413`), since `show_diff` carries a whole file. `Transfer-Encoding` is refused (`501`).
- A refused request is answered and the connection closed.
- Head deadline: a new connection must send a whole request head with a valid token within 10 s (`head_timeout_ms`). The deadline is fixed: new bytes don't move it, so a client without the token can't keep a connection open by trickling a byte now and then (the idle timeout used to restart on every chunk).
- Idle timeout, once a connection sent a valid token: 60 s without data closes it, but only when no request on it is waiting for its answer. `ask_user` can wait for the user for hours.
- Two counts: at most 64 connections with a valid token (more get `503`), and at most 64 without one yet. When the second is full, a new connection closes the oldest waiting one instead of being refused. Both used to share one limit of 64, counted before the token, so any local process could fill it and lock the agent out. The agent sends its head as soon as it connects, so it is never the oldest for long; a process opening connections in a tight loop could still delay it, but no longer hold the server for good. (A process of the same user can do worse anyway, like killing Neovim; the limits are about other users and sandboxed processes.)
- Received chunks are kept in a list and joined only when the whole request may be in, so a large body isn't copied once per chunk.

## MCP tool permissions

The goal is the CLI's behaviour for our own MCP tools:

- **Which tools ask:** `profiles.safe_nvim_tools` is passed as `allowedTools`. Everything else (`open_file`, `show_diff`, `set_quickfix`) goes through Claude's normal permission check, so it asks in the permission float unless a rule or the mode allows it.
- **No URLs:** Neovim treats `scheme://` names as special buffers, and `:edit term://cmd` runs `cmd`. The tools refuse anything matching `^%a[%w+.-]*://` (`tools.resolve`), also in bypass mode and after "don't ask again", so an allowed tool can't become a way to run commands. `set_quickfix` checks every item, because jumping to a `term://` entry would run it too.
- **Files outside the project:** like the CLI's `Read` tool, `open_file` and `show_diff` ask ("File outside the project": Yes / Yes, for this file until the session stops / No) for a file outside the session folder, even when the tool itself is allowed. The session answer is for that one file (resolved path), not every file outside the project; it is kept in `session.file_grants`, which `allowed_without_asking` checks (so the file also shows in `get_open_buffers` and the diagnostics list), and dropped with `command_grants` when the session stops or fails. Without a session there is nothing to keep it in, so the option isn't offered. Not in `bypassPermissions` mode. `show_diff` needs it too: its tab becomes the editor window, which `get_editor_context` reads. Paths are normalized and symlinks followed, so `a/../../x` or a link in the project can't slip out. A file that doesn't exist yet is resolved through its deepest existing folder (`project/link/new` with `link -> /etc` is `/etc/new`); a dangling symlink is refused.
- **The read-only tools too:** they run without a permission prompt, but what the user is looking at may be another project's `.env` or `~/.ssh/config`, which a prompt-injected agent could otherwise read silently. So `get_editor_context`, `get_selection` and `get_diagnostics` with a `path` ask the same question for a buffer whose file is outside the session folder (`read_buffer`; the buffer is checked again after the answer, in case it was closed or renamed meanwhile). `get_diagnostics` without a path and `get_open_buffers` don't ask (a question per file would be noise): they leave files outside the project out and say how many (`outside_project`, or a closing note). In `bypassPermissions` mode everything is shown, as with `open_file`. `get_diagnostics` resolves its `path` like the other tools (from the session folder, symlinks followed) and finds the buffer by its resolved name, not with `bufnr()`, which takes its argument as a pattern.
- **No double prompt:** when the user allows an `mcp__nvim__*` call in the permission float, `permission.lua` passes its `rawInput.path` to `tools.approve()`. The tool's own outside-the-project question is then skipped for that path, once.
- `open_file` also needs a readable regular file; `show_diff` a regular file or a new one. Opening a named pipe (FIFO) would hang Neovim.

## Known gaps and ideas

- Not implemented:
  - Sending images in prompts.
  - A stdio bridge for agents without HTTP MCP. It was planned as `nvim --headless -l mcp/bridge.lua`, relaying stdio to the HTTP server.
- Agents that only send the older `modes`/`models` fields get them converted to config options in `Session:set_config_options`. Those options are switched with `session/set_mode` / `session/set_model`, which was only exercised by a gemini handshake test, back when there was a gemini profile.
- In `question.lua` a long context (plan, big diff) and the options share one scrolling float. The cursor starts at the top; `1`–`9` pick without scrolling down.
- `show_diff` is review-only: it never changes the file.
