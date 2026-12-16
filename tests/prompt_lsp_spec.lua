local config = require('acp_agent.config')
local chat = require('acp_agent.chat')

--- An in-process server that does nothing (vim.lsp.enable attaches enabled
--- servers to the buffers other specs left open).
local function cmd()
  local closing = false
  return {
    request = function(method, _, callback)
      callback(nil, method == 'initialize' and { capabilities = {} } or nil)
      return true, 1
    end,
    notify = function()
      return true
    end,
    is_closing = function()
      return closing
    end,
    terminate = function()
      closing = true
    end,
  }
end

vim.lsp.config('test_org', { cmd = cmd, filetypes = { 'org' } })
vim.lsp.config('test_md', { cmd = cmd, filetypes = { 'markdown' } })
vim.lsp.config('test_all', { cmd = cmd })
vim.lsp.config('test_disabled', { cmd = cmd, filetypes = { 'org' } })
vim.lsp.enable({ 'test_org', 'test_md', 'test_all' })

local function names(opts, filetype)
  config.setup({ prompt_lsp = opts })
  local result = chat.prompt_lsp_names(filetype)
  config.setup({})
  return result
end

return {
  ['auto: enabled servers for the filetype, and those for every filetype'] = function()
    t.eq({ 'test_all', 'test_org' }, names(nil, 'org'))
    t.eq({ 'test_all', 'test_md' }, names(nil, 'markdown'))
  end,
  ['include adds, exclude removes'] = function()
    t.eq({ 'test_disabled', 'test_org' }, names({ include = { 'test_disabled' }, exclude = { 'test_all' } }, 'org'))
    t.eq({}, names({ exclude = { 'test_all', 'test_org' } }, 'org'))
  end,
  ['auto = false: only include'] = function()
    t.eq({ 'test_md' }, names({ auto = false, include = { 'test_md' } }, 'org'))
  end,
  ['a plain list is the include list, auto stays on'] = function()
    t.eq({ 'test_all', 'test_disabled', 'test_org' }, names({ 'test_disabled' }, 'org'))
  end,
  ['lists replace the default, not merge by index'] = function()
    config.setup({ prompt_lsp = { include = { 'a', 'b' } } })
    config.setup({ prompt_lsp = { include = { 'c' } } })
    t.eq({ 'c' }, config.options.prompt_lsp.include)
    config.setup({})
    t.eq({ auto = true, include = {}, exclude = {} }, config.options.prompt_lsp)
  end,
  ['validate'] = function()
    assert(not pcall(config.setup, { prompt_lsp = { auto = 'yes' } }))
    config.setup({})
  end,
}
