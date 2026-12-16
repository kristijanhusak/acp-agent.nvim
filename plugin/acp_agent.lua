-- acp-agent.nvim: AI agent sessions inside Neovim, over the Agent Client
-- Protocol. Only the command is defined here; everything else loads on use.

if vim.g.loaded_acp_agent then
  return
end
vim.g.loaded_acp_agent = true

if vim.fn.has('nvim-0.12') == 0 then
  vim.notify('acp-agent.nvim needs Neovim 0.12 or newer', vim.log.levels.ERROR)
  return
end

vim.api.nvim_create_user_command('AcpAgent', function(cmd)
  require('acp_agent').command(cmd)
end, {
  nargs = '*',
  range = true,
  desc = 'AI agent sessions (ACP)',
  complete = function(arglead, cmdline)
    return require('acp_agent').complete(arglead, cmdline)
  end,
})

-- Default keymaps (<leader>a…); setup() replaces them with yours.
require('acp_agent.keymaps').defaults()
