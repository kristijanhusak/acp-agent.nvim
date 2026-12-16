-- Statusline helpers against a session whose agent fails to start (`false`),
-- with the agent's state filled in by hand.
local data_dir = vim.fn.tempname()
require('acp_agent.config').setup({
  data_dir = data_dir,
  dir = data_dir .. '/sessions',
  agents = { dummy = { label = 'test', cmd = { 'false' } } },
})
local statusline = require('acp_agent.statusline')

local function start()
  local s = require('acp_agent.session').start({ profile = 'dummy', cwd = vim.fn.getcwd() })
  vim.wait(2000, function()
    return s.status == 'error'
  end, 20)
  s.config_options = {
    {
      id = 'model',
      category = 'model',
      currentValue = 'default',
      options = { { value = 'default', name = 'Default', description = 'Opus 5.5 · Best' } },
    },
    { id = 'effort', category = 'thought_level', currentValue = 'high', options = { { value = 'high' } } },
    { id = 'mode', category = 'mode', currentValue = 'default', options = { { value = 'default', name = 'Manual' } } },
  }
  s.usage = { used = 20500, size = 1000000 }
  s.plan = { { status = 'completed' }, { status = 'pending' } }
  s.queue = { 'a', 'b' }
  require('acp_agent.usage').set_rate_limits('dummy', {
    five_hour = { utilization = 0.574, resetsAt = os.time() + 2 * 3600 + 12 * 60 + 30 },
    seven_day = { utilization = 0.12 },
  })
  return s
end

return {
  ['helpers'] = function()
    t.eq('', statusline.model(), 'no session yet')
    local s = start()
    t.eq(true, statusline.is_chat(s.chat.buf))
    t.eq(false, statusline.is_chat(vim.api.nvim_create_buf(false, true)))
    t.eq('dummy', statusline.profile())
    t.eq('test', statusline.label())
    t.eq('Opus 5.5', statusline.model())
    t.eq('high', statusline.effort())
    t.eq('Manual', statusline.mode())
    t.eq('󰒲 2 queued', statusline.queue())
    t.eq('Stopped', statusline.status())
    t.eq('disconnected', statusline.activity())
    t.eq('1/2', statusline.todos())
    t.eq('ctx 20k (2%%)', statusline.context())
    t.eq('5h 57%% (2h13m) · wk 12%%', statusline.limits())
    t.eq('ctx 20k (2%%) · 5h 57%% (2h13m) · wk 12%%', statusline.usage())
    t.eq('new session', statusline.title())
    t.eq('', statusline.file())
    t.eq('󰚩 dummy · Opus 5.5 · high · Manual · 󰒲 2 queued', statusline.parts().info)
    t.eq('disconnected · 1/2', statusline.parts().progress)
    t.eq(2, statusline.data().todos.total)
    assert(statusline.render():find('Opus 5.5', 1, true))
    s:close()
  end,

  ['a statusline computes each field once, and only the ones it shows'] = function()
    local s = start()
    local calls = { model = 0, title = 0 }
    local model_name, title = s.model_name, s.chat.title
    s.model_name = function(...)
      calls.model = calls.model + 1
      return model_name(...)
    end
    s.chat.title = function(...)
      calls.title = calls.title + 1
      return title(...)
    end
    statusline.parts()
    t.eq({ model = 1, title = 0 }, calls, 'parts: model once, no title')
    statusline.model()
    t.eq(2, calls.model, 'each call sees the current state')
    statusline.title()
    t.eq(1, calls.title)
    -- State changed between two statuslines: the next one shows it.
    s.queue = {}
    t.eq('󰚩 dummy · Opus 5.5 · high · Manual', statusline.parts().info)
    s:close()
  end,
}
