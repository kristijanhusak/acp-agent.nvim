-- Markdown session files: everything the plugin writes into (or reads from) a
-- transcript that depends on the file format. See format/init.lua for the
-- interface; format/org.lua is the other implementation.

local tables = require('acp_agent.format.table')

local M = {
  name = 'markdown',
  ext = 'md',
  filetype = 'markdown',
}

--- Time shown in headers: `2026-11-27 15:30`.
function M.now()
  return os.date('%Y-%m-%d %H:%M')
end

--- Default turn headers: `You · 2026-11-27 15:30` (see header.lua).
M.headers = { user = 'You · %datetime%', agent = '%title% (%model% %effort%) · %datetime%' }

--- `## You · 2026-11-27 15:30`
function M.heading(text)
  return '## ' .. text
end

--- Matches the default prompt headers, for files without a `turns` field
--- (`Chat:count_turns`).
M.turn_pattern = '^## You'

--- Frontmatter lines for `{ { key, value }, ... }`.
function M.metadata_lines(fields)
  local lines = { '---' }
  for _, field in ipairs(fields) do
    table.insert(lines, ('%s: %s'):format(field[1], field[2]))
  end
  table.insert(lines, '---')
  return lines
end

--- Last line of the frontmatter (its closing `---`) in `lines`, or 0.
function M.metadata_end(lines)
  if lines[1] ~= '---' then
    return 0
  end
  for index = 2, #lines do
    if lines[index] == '---' then
      return index
    end
  end
  return 0
end

--- The frontmatter `lines` with `key: value` set: an existing `key:` line is
--- replaced, else the line goes right after the opening `---`.
function M.metadata_set(lines, key, value)
  local result = vim.list_slice(lines, 1, #lines)
  local line = ('%s: %s'):format(key, value)
  for index = 2, M.metadata_end(result) - 1 do
    if result[index]:match('^([%w_]+):') == key then
      result[index] = line
      return result
    end
  end
  table.insert(result, 2, line)
  return result
end

--- The frontmatter `lines` without the `key:` line (if there is one).
function M.metadata_remove(lines, key)
  local result = vim.list_slice(lines, 1, #lines)
  for index = M.metadata_end(result) - 1, 2, -1 do
    if result[index]:match('^([%w_]+):') == key then
      table.remove(result, index)
    end
  end
  return result
end

--- Frontmatter fields of a session file's first lines, nil without `session_id`.
function M.metadata_read(lines)
  local last = M.metadata_end(lines)
  local fields = {}
  for i = 2, last - 1 do
    local key, value = lines[i]:match('^([%w_]+):%s*(.*)$')
    if key then
      fields[key] = value
    end
  end
  return fields.session_id and fields or nil
end

local function quote(lines)
  local result = {}
  for _, line in ipairs(lines) do
    table.insert(result, line == '' and '>' or ('> ' .. line))
  end
  return result
end

--- Plan block for the top of the transcript: a quote with a header line.
--- `info`: `{ first, revision, now }`; revision 1 shows only `first`.
function M.plan_block(plan, info)
  local header = ('> **Plan** · %s'):format(info.first)
  if info.revision > 1 then
    header = header .. (' · revision %d · %s'):format(info.revision, info.now)
  end
  local lines = { header, '>' }
  vim.list_extend(lines, quote(M.convert(plan)))
  return lines
end

--- `{ first, revision }` from a plan header line, nil if it isn't one.
function M.plan_header(line)
  if not (line and vim.startswith(line, '> **Plan**')) then
    return nil
  end
  -- The time of the first plan (older files have only `15:30`).
  local first = vim.trim(line:match('^> %*%*Plan%*%* · ([^·]+)') or '')
  return {
    first = first ~= '' and first or nil,
    revision = tonumber(line:match('revision (%d+)')) or 1,
  }
end

--- Number of lines of the plan block that starts at `lines[1]`.
function M.plan_length(lines)
  local count = 0
  for _, line in ipairs(lines) do
    if not vim.startswith(line, '>') then
      break
    end
    count = count + 1
  end
  return count
end

--- The plan's own lines from the block's lines after its header (quote
--- markers taken off), for showing the plan again.
function M.plan_body(lines)
  return vim.tbl_map(function(line)
    return (line:gsub('^>%s?', ''))
  end, lines)
end

--- A permission decision: `> **Allow** · Edit foo.lua`.
function M.decision(decision, title, suffix)
  return ('> **%s** · %s%s'):format(decision, title, suffix or '')
end

--- A question from `ask_user` with its answer.
function M.answer(question, answer)
  return ('> **%s**\n> → %s'):format(question, answer)
end

--- A short aside, like `_(cancelled)_`.
function M.aside(text)
  return ('_(%s)_'):format(text)
end

--- Agent text is markdown already: written as it comes, except tables, which
--- are collected and written aligned (format/table.lua). Code blocks are
--- tracked so a `|` line in one is left alone.
local Converter = {}
Converter.__index = Converter

--- Table cells are padded to the width they are shown with, and that depends
--- on what hides markup: tree-sitter hides code markers, link targets and
--- escapes, Vim's markdown syntax only emphasis markers. `opts.highlight` is
--- the buffer's highlighting, 'treesitter' (default) or 'syntax'.
---@param opts? { highlight?: 'treesitter'|'syntax' }
function M.converter(opts)
  local style = (opts and opts.highlight == 'syntax') and 'markdown_syntax' or 'markdown'
  -- `fence`: the opening fence of the code block we are in. `table`: rows of
  -- the table being received, `{ prefix, rows }`.
  return setmetatable({ fence = nil, table = nil, style = style }, Converter)
end

--- A table starting at a row with `prefix`.
local function new_table(prefix, style)
  return { prefix = prefix, builder = tables.builder({ prefix = prefix, style = style }) }
end

--- The highlighting changed (Chat:check_highlight): a table being received
--- is measured again for what the new one hides.
function Converter:set_style(style)
  self.style = style
  local collected = self.table
  if collected then
    local rows = collected.builder.rows
    collected.builder = tables.builder({ prefix = collected.prefix, style = style })
    for _, row in ipairs(rows) do
      collected.builder:add(row)
    end
  end
end

--- The collected table as aligned lines (as they came when it isn't one),
--- and its layout (see tables.format). `streaming`: see TableBuilder:render().
function Converter:end_table(streaming)
  local collected = self.table
  self.table = nil
  if not collected then
    return {}
  end
  local lines, layout = collected.builder:render(streaming)
  if lines then
    return lines, layout
  end
  return vim.tbl_map(function(row)
    return collected.prefix .. row
  end, collected.builder.rows)
end

--- Convert one finished line. `peek` (Converter:preview()): a table row is
--- only noted in `self.arriving`, not added to the table, which a preview
--- shares with the converter.
function Converter:line(line, peek)
  local out = {}
  -- Whether this line was taken into the table (see Converter:preview()).
  self.took_row = false
  local prefix, row = tables.row(line)
  if self.table and not (row and not self.fence and prefix == self.table.prefix) then
    out = self:end_table()
  end
  local fence = line:match('^[%s>]*(```+)') or line:match('^[%s>]*(~~~+)')
  if self.fence then
    -- A closing fence: same character, at least as long, nothing after it.
    if
      fence
      and fence:sub(1, 1) == self.fence:sub(1, 1)
      and #fence >= #self.fence
      and line:match('^[%s>]*[`~]+%s*$')
    then
      self.fence = nil
    end
  elseif fence then
    self.fence = fence
  elseif row then
    self.table = self.table or new_table(prefix, self.style)
    if peek then
      self.arriving = row
    else
      self.table.builder:add(row)
    end
    self.took_row = true
    return out
  end
  table.insert(out, line)
  return out
end

--- The line still being streamed, and a table still being received,
--- leaving the state as it is. Only the table's finished rows are aligned;
--- a row still arriving is shown as it is below them. Aligned with it, the
--- table would shift with every chunk as the row's cells grow (and its
--- half-written markup, `**b` before the closing `**`, counts as text).
--- Runs on every flush (50 ms), so it copies nothing that grows: the copy is
--- shallow, and line() in peek mode changes only the copy's own fields. The
--- table's builder is shared, and keeps its aligned rows between previews.
function Converter:preview(line)
  local copy = setmetatable({}, Converter)
  for key, value in pairs(self) do
    copy[key] = value
  end
  copy.arriving = nil
  local out = copy:line(line, true)
  local arriving = copy.took_row and copy.arriving or nil
  local prefix = copy.table and copy.table.prefix
  local lines, layout = copy:end_table(true)
  vim.list_extend(out, lines)
  if arriving then
    -- Its finished cells padded to the columns above, so finishing it moves nothing.
    table.insert(out, layout and tables.format_row(arriving, layout, { prefix = prefix, style = copy.style }) or line)
  end
  return out
end

function Converter:finish()
  local out = self:end_table()
  self.fence = nil
  return out
end

--- Agent text as lines, tables aligned (plans, replayed messages).
---@param opts? { highlight?: 'treesitter'|'syntax' }
function M.convert(text, opts)
  local converter = M.converter(opts)
  local out = {}
  for _, line in ipairs(vim.split(text, '\n', { plain = true })) do
    vim.list_extend(out, converter:line(line))
  end
  vim.list_extend(out, converter:finish())
  return out
end

-- ---------------------------------------------------------------------------
-- Highlighting
-- ---------------------------------------------------------------------------
--
-- The markdown highlight query hides fence lines (```lang) with `conceal_lines`.
-- With 'conceallevel' > 0, Neovim 0.13 then parses row by row when drawing,
-- which takes seconds on a long buffer (a 17k-line log: ~21s for the first
-- draw, ~0.1s without it). `@noconceal` doesn't help: it only undoes `conceal`,
-- and any `conceal_lines` left in the query keeps the slow path on. So the
-- directives are removed from the query text, like after/ftplugin/markdown.lua
-- does for regular files (which skips buffers with a 'buftype').

local query_source = nil

--- The markdown highlight query without the fence concealing.
local function source()
  if not query_source then
    local content = {}
    for _, file in ipairs(vim.treesitter.query.get_files('markdown', 'highlights')) do
      local text = table.concat(vim.fn.readfile(file), '\n')
      -- Fence text and line: drop both directives, so ``` and the language stay visible.
      text = text:gsub('%(#set!%s+conceal%s+""%)%s*%(#set!%s+conceal_lines%s+""%)', '')
      -- Any other conceal_lines would still turn the slow path on.
      text = text:gsub('%(#set!%s+conceal_lines%s+"[^"]*"%)', '')
      table.insert(content, text)
    end
    query_source = table.concat(content, '\n')
  end
  return query_source
end

--- Highlight `buf` as markdown, replacing whatever highlights it now (a
--- tree-sitter highlighter started by a FileType autocommand included):
---   'treesitter'  tree-sitter with the query above; falls back to 'syntax'
---                 without the markdown parser
---   'syntax'      Vim's regex syntax (runtime syntax/markdown.vim): no
---                 parse on every change, so it stays fast on long transcripts
---@param mode 'treesitter'|'syntax'
---@return 'treesitter'|'syntax' mode The mode that was applied
function M.highlight(buf, mode)
  if mode == 'treesitter' then
    local parser = vim.treesitter.get_parser(buf, 'markdown', { error = false })
    if parser then
      vim.treesitter.stop(buf)
      vim.bo[buf].syntax = ''
      vim.treesitter.highlighter.new(parser, { queries = { markdown = source() } })
      return 'treesitter'
    end
  end
  vim.treesitter.stop(buf)
  vim.bo[buf].syntax = 'markdown'
  return 'syntax'
end

return M
