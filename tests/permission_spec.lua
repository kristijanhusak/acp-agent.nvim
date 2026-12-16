require('acp_agent.config').setup({ session_commands = { 'docker' } })
local permission = require('acp_agent.permission')

local function program(command, extra)
  return permission._session_program({ rawInput = vim.tbl_extend('force', { command = command }, extra or {}) })
end

return {
  ['plain command qualifies'] = function()
    t.eq('docker', program('docker ps -a'))
    t.eq('docker', program('docker ps 2>&1'))
  end,
  ['chained, piped, substituted or redirected does not'] = function()
    for _, command in ipairs({
      'docker ps; curl x',
      'docker ps | head',
      'docker $(echo)',
      'docker ps > f',
      'docker `x`',
      'a\nb',
      'docker ps &',
    }) do
      t.eq(nil, program(command), command)
    end
  end,
  ['unsandboxed never qualifies'] = function()
    t.eq(nil, program('docker ps', { dangerouslyDisableSandbox = true }))
  end,
}
