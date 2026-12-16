-- :checkhealth acp_agent

local M = {}

function M.check()
  local health = vim.health
  local config = require('acp_agent.config')
  local o = config.options

  health.start('acp-agent.nvim')
  if vim.fn.has('nvim-0.12') == 1 then
    health.ok('Neovim ' .. tostring(vim.version()))
  else
    health.error('Neovim 0.12 or newer is needed, this is ' .. tostring(vim.version()))
  end
  local ok, err = pcall(config.validate)
  if ok then
    health.ok('options are valid')
  else
    health.error('invalid options: ' .. tostring(err))
  end

  health.start('Agent profiles')
  for _, name in ipairs(config.profile_names()) do
    local profile = config.profile(name)
    local cmd = profile.cmd and profile.cmd[1]
    if cmd and vim.fn.executable(cmd) == 1 then
      health.ok(('%s: %s (%s)'):format(name, cmd, vim.fn.exepath(cmd)))
    else
      local advice = cmd == 'claude-agent-acp' and { 'npm install -g @agentclientprotocol/claude-agent-acp' } or nil
      health.warn(('%s: %s is not executable'):format(name, tostring(cmd)), advice)
    end
  end

  health.start('Transcripts')
  local formats = { [o.format] = true }
  for _, name in ipairs(config.profile_names()) do
    formats[config.profile(name).format or o.format] = true
  end
  health.info('session files: ' .. vim.fs.normalize(o.dir))
  if formats.markdown then
    local missing = {}
    for _, lang in ipairs({ 'markdown', 'markdown_inline' }) do
      if not vim.treesitter.language.add(lang) then
        table.insert(missing, lang)
      end
    end
    if o.markdown.highlight == 'syntax' then
      health.ok("markdown: Vim's regex syntax")
    elseif #missing == 0 then
      health.ok(('markdown: tree-sitter (%s)'):format(o.markdown.highlight))
    else
      health.warn(
        'markdown: tree-sitter parser missing: ' .. table.concat(missing, ', '),
        { "Install the parsers, or set markdown.highlight = 'syntax'" }
      )
    end
  end
  if formats.org then
    if vim.lsp.config.org_lsp then
      health.ok('org: org_lsp is configured')
    else
      health.warn('org: no org_lsp config found in vim.lsp.config', {
        'Org transcripts are highlighted by an LSP server; org-lsp is recommended',
      })
    end
  end

  health.start('Prompt LSP servers')
  local chat = require('acp_agent.chat')
  for filetype in pairs({ [o.format] = true, markdown = formats.markdown, org = formats.org }) do
    local names = {}
    for _, name in ipairs(chat.prompt_lsp_names(filetype)) do
      local lsp_config = vim.lsp.config[name]
      if not (lsp_config and lsp_config.cmd) then
        health.warn(('prompt_lsp: no vim.lsp.config for %s'):format(name))
      elseif not lsp_config.filetypes or vim.tbl_contains(lsp_config.filetypes, filetype) then
        table.insert(names, name)
      end
    end
    health.info(('%s prompts: agent_lsp%s'):format(filetype, #names > 0 and (', ' .. table.concat(names, ', ')) or ''))
  end
  if formats.org and not vim.tbl_contains(chat.prompt_lsp_names('org'), 'org_lsp') and vim.lsp.config.org_lsp then
    health.info('org_lsp does not run in org prompts: enable it with vim.lsp.enable() or add it to prompt_lsp.include')
  end

  health.start('Tools')
  local finder = vim.fn.executable('rg') == 1 and 'rg' or vim.fn.executable('fd') == 1 and 'fd' or nil
  if finder then
    health.ok('@file completion index: ' .. finder)
  else
    health.warn('@file completion: neither rg nor fd found, using a slower Lua walk (no .gitignore)')
  end
  local picker_modules = { snacks_picker = 'snacks', fzf_lua = 'fzf-lua' }
  local module = picker_modules[o.picker]
  if module and not pcall(require, module) then
    health.warn(('picker: %s is not available, vim.ui.select is used'):format(module))
  else
    health.ok('picker: ' .. tostring(o.picker))
  end
  local notify = o.notify
  if not notify then
    health.info('desktop notifications: off')
  elseif notify.fn then
    health.ok('desktop notifications: notify.fn')
  elseif notify.cmd and vim.fn.executable(notify.cmd[1]) == 1 then
    health.ok('desktop notifications: ' .. notify.cmd[1])
  else
    health.info('desktop notifications: no command found (set notify.cmd or notify.fn)')
  end
  health.info('state (history, trust, usage): ' .. vim.fs.normalize(o.data_dir))
end

return M
