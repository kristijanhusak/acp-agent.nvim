-- Session files on disk: listing them, archiving and deleting them.
--
-- Archiving is a header field (`archived: <date>`, `#+archived:` in org),
-- not a move: the file stays where it is, so links to it keep working. The
-- resume picker leaves archived sessions out; :AcpAgent unarchive removes the
-- field. Resuming an archived session keeps it archived.
--
-- Deleting removes the transcript, and optionally Claude's own copy of the
-- session (see M.claude_files), per `config.delete_claude_session`.

local config = require('acp_agent.config')
local format = require('acp_agent.format')

local M = {}

--- Header fields of a session file, nil for any other file.
---@return table<string, string>?
function M.read_header(file)
  local fmt = format.for_file(file)
  if not fmt then
    return nil
  end
  local ok, lines = pcall(vim.fn.readfile, file, '', 20)
  if not ok then
    return nil
  end
  return fmt.metadata_read(lines)
end

function M.is_archived(fields)
  return fields ~= nil and fields.archived ~= nil and fields.archived ~= ''
end

--- The name commands use for a session file: its file name without the
--- extension (`2026-12-16-1030-fix-the-bug`).
function M.name(file)
  return vim.fn.fnamemodify(file, ':t:r')
end

---@class acp_agent.SessionFile
---@field file string Full path
---@field name string See M.name()
---@field fields table<string, string> Header fields

--- Session files of every profile, newest first (file names start with the date).
---@return acp_agent.SessionFile[]
function M.list()
  local files, seen = {}, {}
  for _, profile in ipairs(config.profile_names()) do
    local dir = config.session_dir(profile)
    for _, ext in ipairs(format.extensions) do
      for _, file in ipairs(vim.fn.globpath(dir, '*.' .. ext, false, true)) do
        if not seen[file] then
          seen[file] = true
          table.insert(files, file)
        end
      end
    end
  end
  table.sort(files, function(a, b)
    return vim.fs.basename(a) > vim.fs.basename(b)
  end)
  local items = {}
  for _, file in ipairs(files) do
    local fields = M.read_header(file)
    if fields then
      table.insert(items, { file = file, name = M.name(file), fields = fields })
    end
  end
  return items
end

--- The session file named `name` (see M.name()), or nil and why not.
---@return string? file, string? err
function M.find(name)
  local found = {}
  for _, item in ipairs(M.list()) do
    if item.name == name then
      table.insert(found, item.file)
    end
  end
  if #found == 0 then
    return nil, 'no session named ' .. name
  elseif #found > 1 then
    return nil, ('%d sessions are named %s (in different profiles): pick one without a name'):format(#found, name)
  end
  return found[1]
end

--- Buffers that show `file` (names compared exactly: bufnr() takes a pattern).
local function buffers_of(file)
  return vim.tbl_filter(function(buf)
    return vim.api.nvim_buf_get_name(buf) == file
  end, vim.api.nvim_list_bufs())
end

--- Set a header field of `file`, or remove it (`value` nil). Through the
--- transcript buffer when a session has it open, else in the file, reloading
--- any buffer that shows it.
local function set_field(file, key, value)
  local running = require('acp_agent.session').find_by_file(file)
  if running then
    if value then
      running.chat:set_metadata(key, value)
    else
      running.chat:remove_metadata(key)
    end
    running.chat:save()
    return
  end
  local fmt = assert(format.for_file(file))
  -- 'b': written back byte for byte, final newline or not.
  local lines = vim.fn.readfile(file, 'b')
  local header_end = fmt.metadata_end(lines)
  local header = vim.list_slice(lines, 1, header_end)
  header = value and fmt.metadata_set(header, key, value) or fmt.metadata_remove(header, key)
  vim.fn.writefile(vim.list_extend(header, lines, header_end + 1), file, 'b')
  for _, buf in ipairs(buffers_of(file)) do
    if vim.api.nvim_buf_is_loaded(buf) then
      vim.cmd.checktime(buf)
    end
  end
end

function M.archive(file)
  set_field(file, 'archived', os.date('%Y-%m-%dT%H:%M:%S'))
end

function M.unarchive(file)
  set_field(file, 'archived', nil)
end

--- Sessions not archived and not changed for `days` days (by the file's
--- modification time: the transcript is saved at the end of every turn).
---@return acp_agent.SessionFile[]
function M.older_than(days)
  local cutoff = os.time() - days * 24 * 60 * 60
  local session = require('acp_agent.session')
  return vim.tbl_filter(function(item)
    local stat = vim.uv.fs_stat(item.file)
    return not M.is_archived(item.fields)
      and stat ~= nil
      and stat.mtime.sec < cutoff
      and session.find_by_file(item.file) == nil
  end, M.list())
end

--- What Claude keeps of session `id` for `profile` (its `claude_dir`, set by
--- profiles.claude()): the conversation `projects/<folder>/<id>.jsonl`, which
--- `claude --resume` reads, and the `<id>` folders next to it and in
--- `file-history/` and `session-env/`. Found by listing folders, never by a
--- glob pattern. Empty for other agents.
---@return string[]
function M.claude_files(profile, id)
  local dir = profile and profile.claude_dir
  -- Only a plain id: it becomes part of paths that are deleted.
  if not dir or type(id) ~= 'string' or not id:match('^%w[%w-]*$') then
    return {}
  end
  local found = {}
  local function add(path)
    if vim.uv.fs_lstat(path) then
      table.insert(found, path)
    end
  end
  local projects = vim.fs.joinpath(dir, 'projects')
  for name, type in vim.fn.isdirectory(projects) == 1 and vim.fs.dir(projects) or function() end do
    if type == 'directory' then
      add(vim.fs.joinpath(projects, name, id .. '.jsonl'))
      add(vim.fs.joinpath(projects, name, id))
    end
  end
  add(vim.fs.joinpath(dir, 'file-history', id))
  add(vim.fs.joinpath(dir, 'session-env', id))
  return found
end

--- Delete the session file (and its buffers, and its usage), and with
--- `also_claude` Claude's copy of it (M.claude_files). The session must not
--- be running. Returns the paths that couldn't be removed.
---@return string[]
function M.delete(file, also_claude)
  local fields = M.read_header(file) or {}
  local failed = {}
  if also_claude then
    for _, path in ipairs(M.claude_files(config.profile(fields.agent or ''), fields.session_id)) do
      if not pcall(vim.fs.rm, path, { recursive = true, force = true }) then
        table.insert(failed, path)
      end
    end
  end
  for _, buf in ipairs(buffers_of(file)) do
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  if not pcall(vim.fs.rm, file) then
    table.insert(failed, file)
  end
  require('acp_agent.usage').forget(fields.session_id)
  return failed
end

return M
