-- Environment variables the user granted to an agent on request (the MCP tool
-- request_env). The agent starts with only the basics (config.env_keep) and
-- asks for anything else. Granted values are written to a file only the user
-- can read, which the agent sources in the commands that need them
-- (`. <file> && git push`), so the values don't pass through the tool's
-- answer, the transcript or the agent's logs. The agent is told never to
-- read them out, but it runs commands as the user and *can* (`cat <file>`,
-- `echo $TOKEN`): a grant hands the value to the agent, nothing less. A
-- grant lasts until the end of the turn, or until the session stops; files
-- left by a killed Neovim are removed by M.clean_stale().

local M = {}

---@type table<integer, table<string, 'turn'|'session'>> `[session key][name] = scope`
local grants = {}

local function dir()
  return vim.fs.joinpath(vim.fn.stdpath('run'), 'acp-agent-env')
end

--- The file with the granted variables of `session` (it may not exist).
function M.file(session)
  return vim.fs.joinpath(dir(), ('%d-%d.sh'):format(vim.fn.getpid(), session.key))
end

local function quote(value)
  return "'" .. value:gsub("'", [['\'']]) .. "'"
end

--- Write the file of `session` from its grants, or remove it when there are none.
local function write(session)
  local granted = grants[session.key] or {}
  local file = M.file(session)
  if next(granted) == nil then
    vim.uv.fs_unlink(file)
    return
  end
  local names = vim.tbl_keys(granted)
  table.sort(names)
  local lines = {}
  for _, name in ipairs(names) do
    -- From Neovim's own environment, which the agent doesn't get.
    local value = vim.env[name]
    if value then
      table.insert(lines, ('export %s=%s'):format(name, quote(value)))
    end
  end
  vim.fn.mkdir(dir(), 'p', tonumber('700', 8))
  -- Only the user may read it, also if it existed with other permissions.
  local fd = assert(vim.uv.fs_open(file, 'w', tonumber('600', 8)))
  vim.uv.fs_fchmod(fd, tonumber('600', 8))
  vim.uv.fs_write(fd, table.concat(lines, '\n') .. '\n')
  vim.uv.fs_close(fd)
end

--- Grant `names` to `session` for `scope` ('turn' or 'session'). A session
--- grant isn't shortened by a later turn grant. Returns the file.
---@param scope 'turn'|'session'
function M.grant(session, names, scope)
  grants[session.key] = grants[session.key] or {}
  for _, name in ipairs(names) do
    if grants[session.key][name] ~= 'session' then
      grants[session.key][name] = scope
    end
  end
  write(session)
  return M.file(session)
end

--- The turn ended: drop the grants made for it.
function M.end_turn(session)
  local granted = grants[session.key]
  if not granted then
    return
  end
  for name, scope in pairs(granted) do
    if scope == 'turn' then
      granted[name] = nil
    end
  end
  write(session)
end

--- The session stopped (or failed): drop all its grants.
function M.clear(session)
  grants[session.key] = nil
  vim.uv.fs_unlink(M.file(session))
end

local cleaned = false

--- Whether process `pid` exists: kill(pid, 0) sends nothing, it only checks.
--- EPERM: it exists, as another user's process.
local function alive(pid)
  local ok, err = vim.uv.kill(pid, 0)
  return ok ~= nil or (err or ''):match('EPERM') ~= nil
end

--- Remove the files of Neovim processes that are gone. A file is removed when
--- its session stops or Neovim exits, but not when Neovim is killed or
--- crashes: then the granted values would stay on disk until the runtime
--- folder is cleared (usually at logout). Runs once per Neovim, when the
--- first session starts. Returns the number of files removed.
---@return integer
function M.clean_stale()
  if cleaned then
    return 0
  end
  cleaned = true
  local removed = 0
  local handle = vim.uv.fs_scandir(dir())
  while handle do
    local name = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local pid = tonumber(name:match('^(%d+)%-%d+%.sh$'))
    -- A pid reused by another process keeps its file, until a later cleanup.
    if pid and pid ~= vim.fn.getpid() and not alive(pid) then
      if vim.uv.fs_unlink(vim.fs.joinpath(dir(), name)) then
        removed = removed + 1
      end
    end
  end
  return removed
end

-- For tests: run the cleanup again.
function M._reset_cleaned()
  cleaned = false
end

return M
