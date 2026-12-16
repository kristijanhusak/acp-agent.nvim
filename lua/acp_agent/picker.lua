-- Pickers: every list the plugin asks you to choose from (profiles, sessions
-- to resume, running sessions, prompt history, agent options) goes through
-- `M.select`, which uses the `picker` option:
--
--   'vim_ui_select'  vim.ui.select (default)
--   'snacks_picker'  Snacks.picker, with a preview of session files
--   'fzf_lua'        fzf-lua, with a preview of session files
--   'custom'         `custom_picker(entries, opts, on_choice)`
--
-- Snacks or fzf-lua missing: a warning (once) and vim.ui.select.

local M = {}

---@class acp_agent.PickerEntry
---@field text string Display text
---@field idx integer Index in the original list
---@field value any The original item
---@field file? string File to preview (session files)
---@field buf? integer Buffer to preview (a running session's transcript)

---@class acp_agent.PickerOpts
---@field prompt string
---@field kind? string vim.ui.select `kind` (`acp_agent_resume`, `acp_agent_sessions`, ...)
---@field format_item? fun(item: any): string Default: `item.text`, else tostring(item)
---@field preview? fun(item: any): { file?: string, buf?: integer }? What to preview for an item

local warned = {}

local function warn_once(name, message)
  if warned[name] then
    return
  end
  warned[name] = true
  vim.notify('AcpAgent: ' .. message .. ', using vim.ui.select', vim.log.levels.WARN)
end

local function default_format(item)
  if type(item) == 'table' and item.text then
    return item.text
  end
  return tostring(item)
end

---@return acp_agent.PickerEntry[], boolean entries, any entry has a preview
local function entries_of(items, opts)
  local format_item = opts.format_item or default_format
  local entries, has_preview = {}, false
  for idx, item in ipairs(items) do
    local entry = { text = format_item(item), idx = idx, value = item }
    local preview = opts.preview and opts.preview(item)
    if preview then
      entry.file = preview.file
      entry.buf = preview.buf and vim.api.nvim_buf_is_valid(preview.buf) and preview.buf or nil
      has_preview = has_preview or entry.file ~= nil or entry.buf ~= nil
    end
    entries[idx] = entry
  end
  return entries, has_preview
end

local function ui_select(items, opts, on_choice)
  vim.ui.select(items, {
    prompt = opts.prompt,
    kind = opts.kind,
    format_item = opts.format_item or default_format,
  }, function(item)
    on_choice(item)
  end)
end

local backends = {}

backends.vim_ui_select = ui_select

function backends.snacks_picker(items, opts, on_choice)
  local ok, snacks = pcall(require, 'snacks')
  if not (ok and type(snacks) == 'table' and snacks.picker) then
    warn_once('snacks_picker', "picker = 'snacks_picker' but Snacks.picker is not available")
    return ui_select(items, opts, on_choice)
  end
  local entries, has_preview = entries_of(items, opts)
  -- Snacks deep-copies items, so they hold only plain values; the choice maps
  -- back to the original item by index.
  local plain = vim.tbl_map(function(entry)
    return { text = entry.text, idx = entry.idx, file = entry.file, buf = entry.buf }
  end, entries)
  local done = false
  local function finish(entry)
    if done then
      return
    end
    done = true
    vim.schedule(function()
      on_choice(entry and items[entry.idx] or nil)
    end)
  end
  snacks.picker.pick({
    source = 'acp_agent',
    title = opts.prompt,
    items = plain,
    format = 'text',
    preview = has_preview and 'file' or 'none',
    layout = not has_preview and { preset = 'select' } or nil,
    confirm = function(picker, entry)
      -- Before close: closing runs on_close, which would finish with nil.
      finish(entry)
      picker:close()
    end,
    on_close = function()
      finish(nil)
    end,
  })
end

function backends.fzf_lua(items, opts, on_choice)
  local ok, fzf = pcall(require, 'fzf-lua')
  if not ok then
    warn_once('fzf_lua', "picker = 'fzf_lua' but fzf-lua is not available")
    return ui_select(items, opts, on_choice)
  end
  local entries, has_preview = entries_of(items, opts)
  -- Each line is `<index>\t<text>`; fzf shows only the text.
  local lines = {}
  for idx, entry in ipairs(entries) do
    lines[idx] = idx .. '\t' .. entry.text:gsub('[\t\n]', ' ')
  end
  local function entry_of(line)
    local idx = line and tonumber(line:match('^(%d+)\t'))
    return idx and entries[idx] or nil
  end

  local previewer = nil
  if has_preview then
    previewer = {
      _ctor = function()
        local base = require('fzf-lua.previewer.builtin').buffer_or_file
        local p = base:extend()
        function p:parse_entry(line)
          local entry = entry_of(line)
          if entry and entry.buf and vim.api.nvim_buf_is_loaded(entry.buf) then
            return {
              bufnr = entry.buf,
              path = entry.file or vim.api.nvim_buf_get_name(entry.buf),
              tick = vim.b[entry.buf].changedtick,
            }
          end
          if entry and entry.file then
            return base.parse_entry(self, entry.file)
          end
          return { content = { { { 'No preview', 'Comment' } } } }
        end
        return p
      end,
    }
  end

  fzf.fzf_exec(lines, {
    prompt = opts.prompt .. '> ',
    winopts = { title = ' ' .. opts.prompt .. ' ' },
    fzf_opts = { ['--delimiter'] = '\t', ['--with-nth'] = '2..', ['--no-multi'] = true },
    previewer = previewer,
    actions = {
      ['default'] = function(selected)
        local entry = entry_of(selected and selected[1])
        on_choice(entry and items[entry.idx] or nil)
      end,
    },
  })
end

--- Choose one of `items` with the configured picker. `on_choice` gets the
--- chosen item (from `items`), or nil when cancelled (custom pickers and
--- fzf-lua may not call it at all on cancel).
---@param items any[]
---@param opts acp_agent.PickerOpts
---@param on_choice fun(item: any?)
function M.select(items, opts, on_choice)
  local options = require('acp_agent.config').options
  local name = options.picker or 'vim_ui_select'
  if name == 'custom' then
    local entries = entries_of(items, opts)
    return options.custom_picker(entries, { prompt = opts.prompt, kind = opts.kind }, function(entry)
      on_choice(entry and items[entry.idx] or nil)
    end)
  end
  return (backends[name] or ui_select)(items, opts, on_choice)
end

M.backends = vim.tbl_keys(backends)
table.insert(M.backends, 'custom')
table.sort(M.backends)

return M
