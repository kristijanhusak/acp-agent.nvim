-- Archiving (a header field) and deleting session files, with Claude's own copy.
local config = require('acp_agent.config')
local profiles = require('acp_agent.profiles')
local session_files = require('acp_agent.session_files')
local question = require('acp_agent.question')

local id = '0f1231b1-363f-4268-b445-a87e892ea865'
local other_id = '14a6fcf7-cc54-4eb4-99e2-17e41f6f30d0'

--- A scratch setup: `ctx.dir` sessions of profile `claude`, whose Claude
--- config is `ctx.claude`. question.ask answers `ctx.answer` and records specs.
local function with_setup(fn)
  local root = vim.fn.tempname()
  local ctx = { root = root, claude = root .. '/claude', specs = {}, answer = nil }
  vim.fn.mkdir(ctx.claude, 'p')
  config.setup({
    data_dir = root .. '/data',
    dir = root .. '/sessions',
    agents = { claude = profiles.claude({ config_dir = ctx.claude }) },
  })
  ctx.dir = config.session_dir('claude')
  vim.fn.mkdir(ctx.dir, 'p')
  local old_ask = question.ask
  question.ask = function(spec, callback)
    table.insert(ctx.specs, spec)
    callback(ctx.answer and { index = ctx.answer } or nil)
  end
  local ok, err = pcall(fn, ctx)
  question.ask = old_ask
  config.setup({})
  vim.fn.delete(root, 'rf')
  assert(ok, err)
end

local function md_session(dir, name, session_id, title)
  local file = vim.fs.joinpath(dir, name .. '.md')
  vim.fn.writefile({
    '---',
    'title: ' .. title,
    'agent: claude',
    'session_id: ' .. session_id,
    'cwd: /tmp',
    'created: 2026-12-01T10:00:00',
    '---',
    '',
    '## You · 2026-12-01 10:00',
    '',
    'hi',
  }, file)
  return file
end

--- Claude's copy of `session_id` under `claude`: the four places, as Claude has them.
local function claude_copy(claude, session_id)
  local project = vim.fs.joinpath(claude, 'projects', '-tmp')
  vim.fn.mkdir(vim.fs.joinpath(project, session_id, 'tool-results'), 'p')
  vim.fn.writefile({ '{}' }, vim.fs.joinpath(project, session_id .. '.jsonl'))
  vim.fn.mkdir(vim.fs.joinpath(claude, 'file-history', session_id), 'p')
  vim.fn.mkdir(vim.fs.joinpath(claude, 'session-env', session_id), 'p')
end

local function command(...)
  require('acp_agent').command({ fargs = { ... }, range = 0 })
end

local function complete(cmdline)
  return require('acp_agent').complete('', cmdline)
end

return {
  ['archive is a header field; the rest of the file is untouched'] = function()
    with_setup(function(ctx)
      local file = md_session(ctx.dir, '2026-12-01-1000-fix-it', id, 'Fix it')
      local before = vim.fn.readfile(file, 'b')
      command('archive', '2026-12-01-1000-fix-it')
      local fields = session_files.read_header(file)
      assert(session_files.is_archived(fields), 'archived')
      t.eq(vim.list_slice(before, 8), vim.list_slice(vim.fn.readfile(file, 'b'), 9), 'body unchanged')
      t.eq({ '2026-12-01-1000-fix-it' }, complete('AcpAgent unarchive '))
      t.eq({ 'older' }, complete('AcpAgent archive '), 'only "older" left to archive')

      command('unarchive', '2026-12-01-1000-fix-it')
      t.eq(before, vim.fn.readfile(file, 'b'), 'back to the same bytes')
    end)
  end,

  ['resume archived: a picker of the archived sessions only'] = function()
    with_setup(function(ctx)
      local archived = md_session(ctx.dir, '2026-12-01-1000-old', id, 'Old')
      md_session(ctx.dir, '2026-12-01-1100-new', other_id, 'New')
      session_files.archive(archived)
      local picker = require('acp_agent.picker')
      local select, shown = picker.select, {}
      picker.select = function(items, opts)
        table.insert(shown, {
          prompt = opts.prompt,
          files = vim.tbl_map(function(item)
            return vim.fs.basename(item.file)
          end, items),
        })
      end
      local ok, err = pcall(function()
        command('resume', 'archived')
        command('resume')
      end)
      picker.select = select
      assert(ok, err)
      t.eq({ prompt = 'Resume archived session', files = { '2026-12-01-1000-old.md' } }, shown[1])
      t.eq({ '2026-12-01-1100-new.md' }, shown[2].files, 'resume leaves archived ones out')
      t.eq({ 'archived' }, complete('AcpAgent resume '))
    end)
  end,

  ['archive works on org files too'] = function()
    with_setup(function(ctx)
      local org = require('acp_agent.format.org')
      local file = vim.fs.joinpath(ctx.dir, '2026-12-01-1000-org.org')
      local lines =
        org.metadata_lines({ { 'title', 'Org' }, { 'agent', 'claude' }, { 'session_id', id }, { 'cwd', '/tmp' } })
      vim.list_extend(lines, { '', '* You [2026-12-01 Mon 10:00]', 'hi' })
      vim.fn.writefile(lines, file)
      session_files.archive(file)
      assert(session_files.is_archived(session_files.read_header(file)))
      session_files.unarchive(file)
      t.eq(lines, vim.fn.readfile(file))
    end)
  end,

  ['archive older: sessions without activity for that long, after a question'] = function()
    with_setup(function(ctx)
      local old = md_session(ctx.dir, '2026-10-01-1000-old', id, 'Old')
      local recent = md_session(ctx.dir, '2026-12-01-1000-new', other_id, 'New')
      local long_ago = os.time() - 40 * 24 * 60 * 60
      vim.uv.fs_utime(old, long_ago, long_ago)

      ctx.answer = 2 -- cancel
      command('archive', 'older', '30d')
      t.eq(false, session_files.is_archived(session_files.read_header(old)), 'cancelled')
      ctx.answer = 1
      command('archive', 'older', '30d')
      t.eq(true, session_files.is_archived(session_files.read_header(old)))
      t.eq(false, session_files.is_archived(session_files.read_header(recent)))
      assert(table.concat(ctx.specs[2].context, '\n'):find('Old', 1, true))
    end)
  end,

  ["Claude's copy: the four places named by the id, nothing else"] = function()
    with_setup(function(ctx)
      claude_copy(ctx.claude, id)
      claude_copy(ctx.claude, other_id)
      local found = session_files.claude_files(config.profile('claude'), id)
      t.eq(4, #found)
      for _, path in ipairs(found) do
        assert(path:find(id, 1, true), path)
      end
      t.eq({}, session_files.claude_files(config.profile('claude'), '../' .. id), 'only a plain id')
      t.eq({}, session_files.claude_files({ cmd = { 'gemini' } }, id), 'not a Claude profile')
    end)
  end,

  ["delete asks, and removes Claude's copy only when chosen"] = function()
    with_setup(function(ctx)
      claude_copy(ctx.claude, id)
      local file = md_session(ctx.dir, '2026-12-01-1000-a', id, 'A')
      ctx.answer = 3 -- cancel
      command('delete', '2026-12-01-1000-a')
      t.eq(1, vim.fn.filereadable(file), 'cancelled')
      t.eq(3, #ctx.specs[1].options, "with Claude's copy / transcript only / cancel")

      ctx.answer = 2 -- the transcript only
      command('delete', '2026-12-01-1000-a')
      t.eq(0, vim.fn.filereadable(file))
      t.eq(4, #session_files.claude_files(config.profile('claude'), id), "Claude's copy kept")

      file = md_session(ctx.dir, '2026-12-01-1000-b', id, 'B')
      ctx.answer = 1 -- with Claude's copy
      command('delete', '2026-12-01-1000-b')
      t.eq(0, vim.fn.filereadable(file))
      t.eq({}, session_files.claude_files(config.profile('claude'), id), "Claude's copy removed")
      t.eq(1, vim.fn.isdirectory(vim.fs.joinpath(ctx.claude, 'projects', '-tmp')), 'its project folder stays')
    end)
  end,

  ['delete_claude_session decides without asking'] = function()
    with_setup(function(ctx)
      claude_copy(ctx.claude, id)
      config.options.delete_claude_session = false
      md_session(ctx.dir, '2026-12-01-1000-a', id, 'A')
      ctx.answer = 1
      command('delete', '2026-12-01-1000-a')
      t.eq(2, #ctx.specs[1].options, 'delete / cancel')
      t.eq(4, #session_files.claude_files(config.profile('claude'), id), 'kept')

      config.options.delete_claude_session = true
      md_session(ctx.dir, '2026-12-01-1000-b', id, 'B')
      command('delete', '2026-12-01-1000-b')
      t.eq(2, #ctx.specs[2].options)
      t.eq({}, session_files.claude_files(config.profile('claude'), id), 'removed')
      assert(not pcall(config.setup, { delete_claude_session = 'sometimes' }), 'validated')
    end)
  end,
}
