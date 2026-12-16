-- Global keymaps: `keymaps.prefix` .. key for each action in the `keymaps`
-- option. Created at startup by plugin/acp_agent.lua with the defaults (keys
-- you already mapped are kept), and again by setup() with your options
-- (replacing the ones made before).

local M = {}

--- { mode, lhs } of the keymaps made here, deleted before making new ones.
local created = {}

--- Whether setup() made the keymaps (then the startup defaults are skipped).
local from_setup = false

--- Create the keymaps from the options (setup()).
---@param keep_existing? boolean Skip keys that are already mapped
function M.create(keep_existing)
  from_setup = from_setup or not keep_existing
  for _, map in ipairs(created) do
    pcall(vim.keymap.del, map[1], map[2])
  end
  created = {}
  local keymaps = require('acp_agent.config').options.keymaps
  if not keymaps then
    return
  end
  local function set(mode, lhs, rhs, desc)
    if keep_existing and vim.fn.maparg(lhs, mode) ~= '' then
      return
    end
    vim.keymap.set(mode, lhs, rhs, { desc = desc })
    table.insert(created, { mode, lhs })
  end
  for action, key in pairs(keymaps) do
    if action ~= 'prefix' and key then
      local lhs = keymaps.prefix .. key
      set('n', lhs, '<cmd>AcpAgent ' .. action .. '<CR>', 'AcpAgent: ' .. action)
      if action == 'add' then
        set('x', lhs, ':AcpAgent add<CR>', 'AcpAgent: add selection')
      end
    end
  end
end

--- The default keymaps at startup, unless setup() already ran (when it is
--- called from init.lua before plugin/ files are sourced). Keys you mapped
--- yourself are kept.
function M.defaults()
  if not from_setup then
    M.create(true)
  end
end

return M
