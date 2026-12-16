-- The read-only MCP tools ask before showing a file outside the project.
-- Called without a session, so the project is Neovim's cwd.
local tools = require('acp_agent.mcp.tools')
local question = require('acp_agent.question')

local function write(path, lines)
  vim.fn.writefile(lines, path)
end

--- A project folder (the cwd) with `inside.txt`, and `outside.txt` in
--- another folder, both open in buffers. `fn(project, inside_buf, outside_buf)`.
--- `question.ask` answers `answer` (1 yes, 2 no) and records what it was asked.
local function with_files(answer, fn)
  local project = vim.fn.tempname()
  vim.fn.mkdir(project, 'p')
  project = vim.uv.fs_realpath(project)
  local elsewhere = vim.fn.tempname()
  vim.fn.mkdir(elsewhere, 'p')
  local inside, outside = vim.fs.joinpath(project, 'inside.txt'), vim.fs.joinpath(elsewhere, 'outside.txt')
  write(inside, { 'inside 1', 'inside 2' })
  write(outside, { 'secret 1', 'secret 2' })

  local old_cwd, old_ask = vim.fn.getcwd(), question.ask
  local asked = {}
  question.ask = function(spec, callback)
    table.insert(asked, spec)
    callback({ index = answer })
  end
  vim.fn.chdir(project)
  vim.cmd.edit(vim.fn.fnameescape(outside))
  local outside_buf = vim.api.nvim_get_current_buf()
  vim.cmd.edit(vim.fn.fnameescape(inside))
  local inside_buf = vim.api.nvim_get_current_buf()

  local ok, err = pcall(fn, { asked = asked, inside = inside_buf, outside = outside_buf })
  question.ask = old_ask
  vim.cmd('silent! %bwipeout!')
  vim.fn.chdir(old_cwd)
  vim.fn.delete(project, 'rf')
  vim.fn.delete(elsewhere, 'rf')
  assert(ok, err)
end

--- Call a tool, return its text and whether it is an error.
local function call(name, args)
  local text, is_error
  tools.call(name, args or {}, nil, function(result, err)
    text, is_error = result, err == true
  end)
  assert(text, name .. ' answered')
  return text, is_error
end

--- A stand-in session (key 7) in `project`, returned by session.get() while `fn` runs.
local function with_session(project, fn)
  local sessions = require('acp_agent.session')
  local fake = {
    key = 7,
    cwd = project,
    config_option = function()
      return nil
    end,
    set_waiting = function() end,
  }
  local get = sessions.get
  sessions.get = function(key)
    return key == 7 and fake or get(key)
  end
  local ok, err = pcall(fn, fake)
  sessions.get = get
  assert(ok, err)
end

--- Like call(), for session 7.
local function call_in_session(name, args)
  local text, is_error
  tools.call(name, args or {}, 7, function(result, err)
    text, is_error = result, err == true
  end)
  return text, is_error
end

return {
  ['"for the session" allows that file until the session stops'] = function()
    with_files(2, function(ctx)
      with_session(vim.fn.getcwd(), function(fake)
        vim.api.nvim_set_current_buf(ctx.outside)
        -- Answer "Yes, for this file until the session stops".
        question.ask = function(spec, callback)
          table.insert(ctx.asked, spec)
          callback({ index = 2 })
        end
        t.eq('secret 1\nsecret 2', vim.json.decode((call_in_session('get_editor_context'))).text)
        t.eq(3, #ctx.asked[1].options, 'yes, for the session, no')
        t.eq(3, ctx.asked[1].cancel_index, 'no')

        -- Asked once: the second call, and the lists, include it without asking.
        t.eq('secret 1\nsecret 2', vim.json.decode((call_in_session('get_editor_context'))).text)
        t.eq(0, vim.json.decode((call_in_session('get_open_buffers'))).outside_project)
        t.eq(1, #ctx.asked)

        -- Another file outside the project still asks.
        local other = vim.fn.tempname()
        vim.fn.writefile({ 'other' }, other)
        vim.cmd.edit(vim.fn.fnameescape(other))
        call_in_session('get_editor_context')
        t.eq(2, #ctx.asked)
        vim.fn.delete(other)

        -- The session stopped: its grants are gone.
        fake.file_grants = nil
        vim.api.nvim_set_current_buf(ctx.outside)
        call_in_session('get_editor_context')
        t.eq(3, #ctx.asked)
      end)
    end)
  end,

  ['get_open_buffers lists project files and only counts the others'] = function()
    with_files(1, function(ctx)
      local result = vim.json.decode((call('get_open_buffers')))
      t.eq(1, #result.buffers)
      t.eq(vim.api.nvim_buf_get_name(ctx.inside), result.buffers[1].path)
      t.eq(1, result.outside_project)
      t.eq(0, #ctx.asked)
    end)
  end,

  ['get_editor_context reads a project file without asking'] = function()
    with_files(2, function(ctx)
      local result = vim.json.decode((call('get_editor_context')))
      t.eq('inside 1\ninside 2', result.text)
      t.eq(0, #ctx.asked)
    end)
  end,

  ['get_editor_context asks for a file outside the project'] = function()
    with_files(2, function(ctx)
      vim.api.nvim_set_current_buf(ctx.outside)
      local text, is_error = call('get_editor_context')
      t.eq(true, is_error)
      assert(not text:find('secret'), text)
      t.eq('File outside the project', ctx.asked[1].title)
    end)
    with_files(1, function(ctx)
      vim.api.nvim_set_current_buf(ctx.outside)
      t.eq('secret 1\nsecret 2', vim.json.decode((call('get_editor_context'))).text)
      t.eq(1, #ctx.asked)
    end)
  end,

  ['get_selection asks for a file outside the project'] = function()
    with_files(2, function(ctx)
      vim.api.nvim_set_current_buf(ctx.outside)
      vim.api.nvim_buf_set_mark(ctx.outside, '<', 1, 0, {})
      vim.api.nvim_buf_set_mark(ctx.outside, '>', 2, 0, {})
      local text, is_error = call('get_selection')
      t.eq(true, is_error)
      assert(not text:find('secret'), text)
      t.eq(1, #ctx.asked)
    end)
  end,

  ['get_diagnostics leaves out files outside the project, or asks for one by path'] = function()
    with_files(2, function(ctx)
      local ns = vim.api.nvim_create_namespace('tools_spec')
      vim.diagnostic.set(ns, ctx.inside, { { lnum = 0, col = 0, message = 'inside problem', severity = 1 } })
      vim.diagnostic.set(ns, ctx.outside, { { lnum = 0, col = 0, message = 'secret problem', severity = 1 } })

      local text = call('get_diagnostics')
      assert(text:find('inside problem', 1, true), text)
      assert(not text:find('secret problem', 1, true), text)
      assert(text:find('1 diagnostics in 1 open files outside the project', 1, true), text)
      t.eq(0, #ctx.asked)

      local by_path, is_error = call('get_diagnostics', { path = vim.api.nvim_buf_get_name(ctx.outside) })
      t.eq(true, is_error)
      assert(not by_path:find('secret problem', 1, true), by_path)
      t.eq(1, #ctx.asked)

      t.eq(
        ('%s:1:1: ERROR: inside problem'):format(vim.api.nvim_buf_get_name(ctx.inside)),
        call('get_diagnostics', { path = 'inside.txt' })
      )
    end)
  end,
}
