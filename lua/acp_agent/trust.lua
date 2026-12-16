-- Workspace trust.
-- Agents started over ACP never show Claude's "Do you trust this folder?"
-- dialog, but they still load the project's Claude settings, hooks and MCP
-- servers, which run outside the sandbox. So before a session starts, the
-- user trusts the folder, after seeing that configuration:
--   * The folder and its subfolders, like Claude's own trust (symlinks
--     resolved). Not the folders above it, and Claude's own trust list
--     doesn't count.
--   * The trust is for the configuration the user saw: its fingerprint is
--     stored, and when it changes (a `git pull` adds a hook) the user is asked
--     again.

local bit = require('bit')
local config = require('acp_agent.config')

local M = {}

local function trust_file()
  return config.data_path('trusted.json')
end

--- Project files that make Claude run code or change its rules: hooks,
--- permissions, sandbox settings, environment (settings files), MCP servers.
local config_files = { '.claude/settings.json', '.claude/settings.local.json', '.mcp.json' }
--- Hook scripts, any depth: what the hooks in the settings run.
local hooks_dir = '.claude/hooks'
--- Bytes read from one file, and from all of them together, for one question.
--- A file past either limit isn't read: it shows as a note and is
--- fingerprinted by its size, modification time and inode.
local max_file_bytes = 1024 * 1024
local max_total_bytes = 4 * 1024 * 1024

local type_names = {
  directory = 'a folder',
  fifo = 'a named pipe',
  socket = 'a socket',
  char = 'a device',
  block = 'a device',
}

--- Note shown instead of a file that isn't a regular file.
local function not_regular(type)
  return { content = ('(not shown: %s, not a regular file)'):format(type_names[type] or type), note = true }
end

--- A project file for the question: `{ content, fingerprint? }`, nil when it
--- doesn't exist (or can't be opened). The files come from the project, so
--- anyone who can push to it chooses them: only regular files are read, and
--- at most `limit` bytes. Opening a named pipe would wait for a writer (and
--- Neovim with it, beyond SIGTERM), and a link to /dev/zero would never end.
---@param limit integer
---@return { content: string, fingerprint?: string }?
local function read_project_file(path, limit)
  local stat = vim.uv.fs_stat(path)
  if not stat then
    return nil
  end
  if stat.type ~= 'file' then
    return not_regular(stat.type)
  end
  -- Non-blocking: should it have become a named pipe since the stat, the
  -- open returns at once, and fstat below sees what was opened.
  local flags = bit.bor(vim.uv.constants.O_RDONLY, vim.uv.constants.O_NONBLOCK)
  local fd = vim.uv.fs_open(path, flags, 0)
  if not fd then
    return nil
  end
  local ok, result = pcall(function()
    local opened = assert(vim.uv.fs_fstat(fd))
    if opened.type ~= 'file' then
      return not_regular(opened.type)
    end
    if opened.size > limit then
      return {
        content = ('(not shown: %d bytes, more than the trust question reads. Open the file to read it.)'):format(
          opened.size
        ),
        fingerprint = ('%d %d.%09d %d'):format(opened.size, opened.mtime.sec, opened.mtime.nsec, opened.ino),
        note = true,
      }
    end
    -- Exactly `size` bytes: a file that grows meanwhile can't make it read more.
    local chunks, read = {}, 0
    while read < opened.size do
      local chunk = assert(vim.uv.fs_read(fd, opened.size - read, read))
      if chunk == '' then
        break
      end
      table.insert(chunks, chunk)
      read = read + #chunk
    end
    return { content = table.concat(chunks) }
  end)
  vim.uv.fs_close(fd)
  return ok and result or nil
end

--- The plugin's own files (the trust list).
local function read_file(path)
  local file = io.open(path, 'rb')
  if not file then
    return nil
  end
  local content = file:read('*a')
  file:close()
  return content
end

local function read_json(path)
  local content = read_file(path)
  local ok, data = pcall(vim.json.decode, content or '')
  return ok and data or nil
end

--- The folder as trust knows it: normalized and with symlinks resolved, so a
--- link can't borrow a trusted folder's name.
function M.key(dir)
  dir = vim.fs.normalize(dir)
  return vim.uv.fs_realpath(dir) or dir
end

--- Folders whose Claude config applies to a session in `dir`: the folder,
--- and the root of its git repository when that is another folder.
local function config_roots(dir)
  local roots = { dir }
  local git_root = vim.fs.root(dir, '.git')
  if git_root and M.key(git_root) ~= dir then
    table.insert(roots, M.key(git_root))
  end
  return roots
end

local function by_path(a, b)
  return a.path < b.path
end

--- Words of the strings in a decoded config (`value`) that may name a file,
--- into the set `words`: split at whitespace, shell operators and `=`, quotes
--- taken off, `$CLAUDE_PROJECT_DIR` replaced by `root`. Every string, not
--- only known command fields: hooks, `statusLine`, the `*Helper` commands and
--- MCP servers' `command` and `args` all run something, and so may fields
--- added later.
local function collect_words(value, root, words)
  if type(value) == 'string' then
    local text = value:gsub('%$%{?CLAUDE_PROJECT_DIR%}?', (root:gsub('%%', '%%%%')))
    for word in text:gmatch('[^%s;&|()<>=]+') do
      word = word:gsub('[\'"]', '')
      if word ~= '' then
        words[word] = true
      end
    end
  elseif type(value) == 'table' then
    for _, item in pairs(value) do
      collect_words(item, root, words)
    end
  end
end

--- Regular files inside `roots` that `words` name, as real paths, into the
--- set `named`. A relative word is tried from `dir` (where Claude runs
--- commands) and from `root` (the folder of the config naming it).
local function named_files(words, dir, root, roots, named)
  for word in pairs(words) do
    if not (word:match('^~') or word:match('^%a[%w+.-]*://')) then
      local candidates = word:sub(1, 1) == '/' and { word }
        or { vim.fs.joinpath(dir, word), vim.fs.joinpath(root, word) }
      for _, candidate in ipairs(candidates) do
        local real = vim.uv.fs_realpath(candidate)
        local stat = real and vim.uv.fs_stat(real)
        if stat and stat.type == 'file' then
          for _, project_root in ipairs(roots) do
            if vim.fs.relpath(project_root, real) then
              named[real] = true
              break
            end
          end
        end
      end
    end
  end
end

--- Read `entries` (`{ path, ... }`, sorted) into `files`, spending `budget`
--- bytes at most. Returns what is left of it.
local function read_entries(entries, budget, files)
  for _, entry in ipairs(entries) do
    local file = read_project_file(entry.path, math.min(max_file_bytes, budget))
    if not file and entry.hook then
      -- Listed in the hooks folder, but it can't be opened (e.g. a dangling link).
      file = { content = '(unreadable)', note = true }
    end
    if file then
      file.path = entry.path
      file.named = entry.named
      if not file.fingerprint then
        budget = budget - #file.content
      end
      table.insert(files, file)
      entry.file = file
    end
  end
  return budget
end

--- The project's Claude config, sorted by path: per existing file
--- `{ path, content }`, plus
---   `fingerprint`  replaces `content` in the fingerprint of a file too
---                  large to read (see read_project_file)
---   `note`         `content` is a note about the file, not the file
---   `named`        not a config file or hook, but a project file that the
---                  config names (a script a hook runs, an MCP server's
---                  script): editing it changes what runs, so it is shown
---                  and fingerprinted too. Only files named in the config
---                  itself: what those scripts run in turn isn't followed.
---@return { path: string, content: string, fingerprint?: string, note?: boolean, named?: boolean }[]
function M.project_config(dir)
  local roots = config_roots(dir)
  -- Paths first, sorted, so the byte budget goes to the same files every time.
  local entries = {}
  for _, root in ipairs(roots) do
    for _, name in ipairs(config_files) do
      table.insert(entries, { path = vim.fs.joinpath(root, name), root = root, config = true })
    end
    local hooks = vim.fs.joinpath(root, hooks_dir)
    if vim.fn.isdirectory(hooks) == 1 then
      for name, type in vim.fs.dir(hooks, { depth = 5 }) do
        if type ~= 'directory' then
          table.insert(entries, { path = vim.fs.joinpath(hooks, name), hook = true })
        end
      end
    end
  end
  table.sort(entries, by_path)

  local files = {}
  local budget = read_entries(entries, max_total_bytes, files)

  -- Files the config files name, other than the ones already listed.
  local listed, named = {}, {}
  for _, file in ipairs(files) do
    listed[vim.uv.fs_realpath(file.path) or file.path] = true
  end
  for _, entry in ipairs(entries) do
    local file = entry.file
    if entry.config and file and not file.note then
      local ok, decoded = pcall(vim.json.decode, file.content, { luanil = { object = true, array = true } })
      if ok then
        local words = {}
        collect_words(decoded, entry.root, words)
        named_files(words, dir, entry.root, roots, named)
      end
    end
  end
  local named_entries = {}
  for path in pairs(named) do
    if not listed[path] then
      table.insert(named_entries, { path = path, named = true })
    end
  end
  table.sort(named_entries, by_path)
  read_entries(named_entries, budget, files)

  table.sort(files, by_path)
  return files
end

--- Fingerprint of the config: changes when any file is added, removed or edited.
function M.fingerprint(files)
  local parts = {}
  for _, file in ipairs(files) do
    table.insert(parts, file.path .. '\0' .. (file.fingerprint or file.content))
  end
  return vim.fn.sha256(table.concat(parts, '\0'))
end

--- `[folder] = { config = fingerprint, trusted_at = date }`. Entries of an
--- older format (`true`) don't count: they were made without seeing the config.
local function load_list()
  local list = read_json(trust_file())
  return type(list) == 'table' and list or {}
end

local function save_list(list)
  vim.fn.mkdir(vim.fs.dirname(trust_file()), 'p')
  vim.fn.writefile({ vim.json.encode(vim.tbl_isempty(list) and vim.empty_dict() or list) }, trust_file())
end

--- The trusted folder that covers `dir`: `dir` itself or the nearest folder
--- above it in the trust list, like Claude's trust, which covers subfolders.
--- nil when none does.
---@return string?
function M.covering(dir)
  dir = M.key(dir)
  local list = load_list()
  if type(list[dir]) == 'table' then
    return dir
  end
  for parent in vim.fs.parents(dir) do
    if type(list[parent]) == 'table' then
      return parent
    end
  end
end

--- 'trusted', 'changed' (trusted with another config) or 'unknown'.
function M.status(dir, fingerprint)
  local entry = load_list()[M.key(dir)]
  if type(entry) ~= 'table' then
    return 'unknown'
  end
  return entry.config == fingerprint and 'trusted' or 'changed'
end

--- Trust `dir` with its current config (or the given fingerprint: the one the
--- user saw).
function M.add(dir, fingerprint)
  dir = M.key(dir)
  local list = load_list()
  list[dir] =
    { config = fingerprint or M.fingerprint(M.project_config(dir)), trusted_at = os.date('%Y-%m-%dT%H:%M:%S') }
  save_list(list)
end

--- Remove `dir` from the trust list. Returns whether it was in it (a
--- subfolder trusted through its parent isn't).
---@return boolean
function M.remove(dir)
  local list = load_list()
  local key = M.key(dir)
  local found = list[key] ~= nil
  list[key] = nil
  save_list(list)
  return found
end

--- The question's text: the folder, what trusting means, and the config.
local function context(dir, files, changed)
  local lines = { dir, '' }
  if changed then
    table.insert(lines, "**This folder's Claude configuration changed since you trusted it.**")
    table.insert(lines, '')
  end
  table.insert(lines, "The agent will load this project's Claude settings, hooks and MCP servers,")
  table.insert(lines, 'which run outside the sandbox, and will be able to read and change files here.')
  table.insert(lines, 'Trusting this folder also trusts its subfolders.')
  table.insert(lines, '')
  if #files == 0 then
    table.insert(lines, 'This project has no Claude configuration.')
    return lines
  end
  local not_shown = #vim.tbl_filter(function(file)
    return file.note
  end, files)
  if not_shown > 0 then
    table.insert(
      lines,
      ('**%d %s below %s not shown: open %s before trusting this folder.**'):format(
        not_shown,
        not_shown == 1 and 'file' or 'files',
        not_shown == 1 and 'is' or 'are',
        not_shown == 1 and 'it' or 'them'
      )
    )
    table.insert(lines, '')
  end
  -- Every line of every file: "Yes" works once the end was in view, so what
  -- is trusted is what was shown (files too large to read are notes, above).
  table.insert(lines, 'Its Claude configuration (read it to the end):')
  for _, file in ipairs(files) do
    local content = vim.split(file.content, '\n', { plain = true, trimempty = true })
    local language = file.path:match('%.json$') and 'json' or ''
    table.insert(lines, '')
    local about = file.named and ', named in the config' or ''
    table.insert(lines, ('`%s` (%d lines%s)'):format(file.path, #content, about))
    -- A fence longer than any backtick run inside, so the file can't end it.
    local longest = 0
    for run in file.content:gmatch('`+') do
      longest = math.max(longest, #run)
    end
    local fence = string.rep('`', math.max(3, longest + 1))
    table.insert(lines, fence .. language)
    vim.list_extend(lines, content)
    table.insert(lines, fence)
  end
  return lines
end

-- For tests.
M._context = context

--- Calls `on_trusted()` if the folder is trusted with its current config,
--- asking the user first if needed.
function M.check(profile, cwd, on_trusted)
  -- A session in a subfolder of a trusted folder is covered by it, as in
  -- Claude: its config (and whether it changed) is the trusted folder's,
  -- and so is the question when it changed. A subfolder's own `.claude/`
  -- isn't asked about separately, as Claude doesn't either.
  local dir = M.covering(cwd) or M.key(cwd)
  local files = M.project_config(dir)
  local fingerprint = M.fingerprint(files)
  local status = M.status(dir, fingerprint)
  if status == 'trusted' then
    return on_trusted()
  end

  require('acp_agent.question').ask({
    title = status == 'changed' and 'Claude config changed: trust it?' or 'Trust this folder?',
    profile = profile.name,
    context = context(dir, files, status == 'changed'),
    filetype = 'markdown',
    must_read = true,
    options = {
      { label = 'Yes, trust this folder', icon = '✓' },
      { label = 'No', icon = '✗' },
    },
    cancel_index = 2,
  }, function(result)
    if not (result and result.index == 1) then
      vim.notify('AcpAgent: folder not trusted, session not started', vim.log.levels.WARN)
      return
    end
    -- The config the user saw, not whatever is there by now.
    M.add(dir, fingerprint)
    on_trusted()
  end)
end

return M
