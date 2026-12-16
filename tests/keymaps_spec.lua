local config = require('acp_agent.config')
local keymaps = require('acp_agent.keymaps')

vim.g.mapleader = ' '

local function rhs(lhs, mode)
  local map = vim.fn.maparg(lhs, mode or 'n', false, true)
  return map.rhs
end

--- Setup with `opts`, then restore the defaults (no keymaps left behind).
local function with_setup(opts, fn)
  require('acp_agent').setup(opts)
  local ok, err = pcall(fn)
  config.setup({ keymaps = false })
  keymaps.create()
  config.setup({})
  assert(ok, err)
end

return {
  ['defaults under <leader>a, kept when already mapped'] = function()
    vim.keymap.set('n', ' an', '<cmd>echo "mine"<CR>')
    keymaps.defaults()
    t.eq('<cmd>AcpAgent toggle<CR>', rhs(' aa'))
    t.eq('<cmd>AcpAgent rename<CR>', rhs(' aR'))
    t.eq(':AcpAgent add<CR>', rhs(' ad', 'x'))
    t.eq('<cmd>echo "mine"<CR>', rhs(' an'))
    vim.keymap.del('n', ' an')
    keymaps.create() -- as setup() would; replaces the defaults
    t.eq('<cmd>AcpAgent new<CR>', rhs(' an'))
    config.setup({ keymaps = false })
    keymaps.create()
    t.eq(nil, rhs(' aa'))
    config.setup({})
  end,
  ['prefix moves every key, single keys can change or go'] = function()
    with_setup({ keymaps = { prefix = '<leader>c', new = 'N', cancel = false, trust = 't' } }, function()
      t.eq('<cmd>AcpAgent toggle<CR>', rhs(' ca'))
      t.eq('<cmd>AcpAgent new<CR>', rhs(' cN'))
      t.eq('<cmd>AcpAgent trust<CR>', rhs(' ct'))
      t.eq(nil, rhs(' cc'))
      t.eq(nil, rhs(' aa'))
    end)
  end,
  ['keymaps = false: none'] = function()
    with_setup({ keymaps = false }, function()
      t.eq(nil, rhs(' aa'))
      t.eq(nil, rhs(' ad', 'x'))
    end)
  end,
  ['setup before the plugin file keeps its keymaps'] = function()
    with_setup({ keymaps = { prefix = '<leader>x' } }, function()
      keymaps.defaults() -- plugin/acp_agent.lua sourced after setup()
      t.eq(nil, rhs(' aa'))
      t.eq('<cmd>AcpAgent toggle<CR>', rhs(' xa'))
    end)
  end,
  ['validate'] = function()
    for _, keys in ipairs({ { prefix = 1 }, { toggle = 1 }, 'x' }) do
      assert(not pcall(config.setup, { keymaps = keys }), vim.inspect(keys))
    end
    config.setup({})
  end,
}
