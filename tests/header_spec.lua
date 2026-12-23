-- Turn headers, written by a session whose agent is replaced by a stub.
local config = require('acp_agent.config')
local header = require('acp_agent.header')

local function with_session(opts, fn)
  local dir = vim.fn.tempname()
  config.setup(vim.tbl_extend('force', {
    data_dir = dir,
    dir = dir .. '/sessions',
    agents = { dummy = { label = 'test', title = 'Claude', cmd = { 'false' } } },
  }, opts))
  local s = require('acp_agent.session').start({ profile = 'dummy', cwd = vim.fn.getcwd() })
  vim.wait(2000, function()
    return s.status == 'error'
  end, 20)
  s.id = 'abc'
  s.status = 'idle'
  s.client = { request = function() end, notify = function() end, stop = function() end }
  s.config_options = {
    { id = 'model', category = 'model', currentValue = 'opus', options = { { value = 'opus', name = 'Opus 5.6' } } },
    {
      id = 'effort',
      category = 'thought_level',
      currentValue = 'medium',
      options = { { value = 'medium', name = 'Medium' } },
    },
    { id = 'mode', category = 'mode', currentValue = 'auto', options = { { value = 'auto', name = 'Auto' } } },
  }
  local ok, err = xpcall(fn, debug.traceback, s)
  s.chat:stop_spinner()
  s:close()
  config.setup({})
  assert(ok, err)
end

--- Lines of the transcript that are turn headers.
local function headings(s, prefix)
  return vim.tbl_filter(function(line)
    return vim.startswith(line, prefix)
  end, vim.api.nvim_buf_get_lines(s.chat.buf, 0, -1, false))
end

local full = '%title% %model% %effort% %mode% %datetime%'

return {
  ['default headers'] = function()
    for name, case in pairs({
      markdown = {
        '## ',
        '^## You · %d+%-%d+%-%d+ %d+:%d+$',
        '^## Claude %(Opus 5%.6 Medium%) · %d+%-%d+%-%d+ %d+:%d+$',
      },
      org = {
        '* ',
        '^%* You %[%d+%-%d+%-%d+ %a+ %d+:%d+%]$',
        '^%* Claude %(Opus 5%.6 Medium%) %[%d+%-%d+%-%d+ %a+ %d+:%d+%]$',
      },
    }) do
      with_session({ format = name }, function(s)
        s:run_turn('hi')
        local lines = headings(s, case[1])
        t.eq(2, #lines)
        assert(lines[1]:match(case[2]), lines[1])
        assert(lines[2]:match(case[3]), lines[2])
      end)
    end
  end,

  ['custom headers'] = function()
    with_session({ format = 'org', headers = { user = 'Me (%profile%)', agent = full } }, function(s)
      s:run_turn('hi')
      local lines = headings(s, '* ')
      t.eq('* Me (dummy)', lines[1])
      assert(lines[2]:match('^%* Claude Opus 5%.6 Medium Auto %[.+%]$'), lines[2])
    end)
  end,

  ['empty values leave no extra space'] = function()
    with_session({ headers = { agent = full } }, function(s)
      s.config_options = {}
      t.eq('Claude NOW', header.text(s, 'agent', 'NOW'))
    end)
  end,

  ['turns are counted with any prompt header, also after it changed'] = function()
    for _, format in ipairs({ 'markdown', 'org' }) do
      with_session({ format = format, headers = { user = 'Me' } }, function(s)
        s:run_turn('one')
        config.options.headers.user = 'Someone else'
        s:run_turn('two')
        t.eq(2, s.chat:count_turns())
        local function message(role, text)
          return { role = role, content = { type = 'text', text = text } }
        end
        s:apply_replay({
          message('user', 'one'),
          message('agent', 'a'),
          message('user', 'two'),
          message('agent', 'b'),
          message('user', 'three'),
          message('agent', 'c'),
        })
        t.eq(3, s.chat:count_turns())
        t.eq(2, #vim.tbl_filter(function(line)
          return line:find('(native)', 1, true) ~= nil
        end, vim.api.nvim_buf_get_lines(s.chat.buf, 0, -1, false)))
      end)
    end
  end,

  ['files without a turns field: default headers are counted'] = function()
    with_session({}, function(s)
      s:run_turn('one')
      s:run_turn('two')
      s.chat:remove_metadata('turns')
      t.eq(2, s.chat:count_turns())
    end)
  end,

  ['a wrong template is an error'] = function()
    local ok, err = pcall(config.setup, { headers = { agent = '%modle%' } })
    config.setup({})
    t.eq(false, ok)
    assert(tostring(err):find('unknown %modle%', 1, true), err)
  end,
}
