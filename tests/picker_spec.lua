local config = require('acp_agent.config')
local picker = require('acp_agent.picker')

local items = {
  { text = 'first', file = '/tmp/a.md' },
  { text = 'second', file = '/tmp/b.md' },
}
local opts = {
  prompt = 'Pick',
  kind = 'acp_agent_test',
  preview = function(item)
    return { file = item.file }
  end,
}

--- Run `fn` with `options` set, then restore them.
local function with(options, fn)
  local saved = {}
  for key, value in pairs(options) do
    saved[key] = config.options[key]
    config.options[key] = value
  end
  local ok, err = pcall(fn)
  for key in pairs(options) do
    config.options[key] = saved[key]
  end
  assert(ok, err)
end

--- Stub vim.ui.select (choosing `index`) and vim.notify; returns the calls.
local function stub(index)
  local calls = { select = {}, notify = {} }
  local select, notify = vim.ui.select, vim.notify
  vim.ui.select = function(list, select_opts, on_choice)
    table.insert(calls.select, { list = list, opts = select_opts })
    on_choice(list[index], index)
  end
  vim.notify = function(message, level)
    table.insert(calls.notify, { message, level })
  end
  calls.restore = function()
    vim.ui.select, vim.notify = select, notify
  end
  return calls
end

return {
  ['vim_ui_select by default, with item.text'] = function()
    t.eq('vim_ui_select', config.options.picker)
    local calls = stub(2)
    local chosen
    picker.select(items, opts, function(item)
      chosen = item
    end)
    calls.restore()
    t.eq(items[2], chosen)
    t.eq('Pick', calls.select[1].opts.prompt)
    t.eq('acp_agent_test', calls.select[1].opts.kind)
    t.eq('first', calls.select[1].opts.format_item(items[1]))
    t.eq(0, #calls.notify)
  end,
  ['format_item and plain strings'] = function()
    local calls = stub(1)
    picker.select({ 'a\nb' }, {
      prompt = 'History',
      format_item = function(text)
        return (text:gsub('\n', ' ⏎ '))
      end,
    }, function() end)
    calls.restore()
    t.eq('a ⏎ b', calls.select[1].opts.format_item('a\nb'))
  end,
  ['missing snacks or fzf-lua: one warning, then vim.ui.select'] = function()
    for _, name in ipairs({ 'snacks_picker', 'fzf_lua' }) do
      with({ picker = name }, function()
        local calls = stub(1)
        local chosen = {}
        picker.select(items, opts, function(item)
          table.insert(chosen, item)
        end)
        picker.select(items, opts, function(item)
          table.insert(chosen, item)
        end)
        calls.restore()
        t.eq({ items[1], items[1] }, chosen, name)
        t.eq(1, #calls.notify, name)
        t.eq(vim.log.levels.WARN, calls.notify[1][2], name)
        assert(calls.notify[1][1]:find(name, 1, true), calls.notify[1][1])
      end)
    end
  end,
  ['custom picker gets entries and maps the choice back'] = function()
    local got
    with({
      picker = 'custom',
      custom_picker = function(entries, picker_opts, on_choice)
        got = { entries = entries, opts = picker_opts }
        on_choice(entries[2])
      end,
    }, function()
      local chosen
      picker.select(items, opts, function(item)
        chosen = item
      end)
      t.eq(items[2], chosen)
    end)
    t.eq({ prompt = 'Pick', kind = 'acp_agent_test' }, got.opts)
    t.eq({ text = 'first', idx = 1, value = items[1], file = '/tmp/a.md' }, got.entries[1])
  end,
  ['validate rejects unknown pickers and a missing custom_picker'] = function()
    for _, options in ipairs({ { picker = 'telescope' }, { picker = 'custom', custom_picker = nil } }) do
      with(options, function()
        assert(not pcall(config.validate), vim.inspect(options))
      end)
    end
    with({ picker = 'fzf_lua' }, config.validate)
  end,
}
