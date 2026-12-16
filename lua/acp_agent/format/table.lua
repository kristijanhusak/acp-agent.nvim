-- Tables in session files (org) and plan floats (markdown), aligned as Org
-- (and markdown formatters) align them: every cell of a column padded to the
-- widest one, so the `|` line up. Widths are what the window shows. With
-- 'conceallevel' set, markup is hidden (`**b**` shows as `b`, a link as its
-- text), so it isn't counted.
--
-- The agent writes tables row by row. The org converter (format/md_to_org.lua)
-- collects the rows of a table and writes them through M.format() once it
-- ends; while it streams, its preview shows it aligned so far. markdown.lua
-- aligns the tables of a whole plan at once.

local config = require('acp_agent.config')

local M = {}

--- `prefix, row` of a line that may be a table row: what comes before the
--- first `|` (indent, and `>` quote markers in markdown), and the row from it.
--- nil for other lines.
---@return string? prefix, string? row
function M.row(line)
  return line:match('^([%s>]*)(|.*)$')
end

--- Cells of a markdown row, trimmed. `\|` is a `|` in a cell, not a separator.
--- Also whether the last cell is open: without its closing `|` yet.
---@return string[] cells, boolean open
local function split(row)
  local cells, start, i = {}, 2, 2
  while true do
    i = row:find('[\\|]', i)
    if not i then
      break
    end
    if row:sub(i, i) == '\\' then
      i = i + 2
    else
      table.insert(cells, vim.trim(row:sub(start, i - 1)))
      start, i = i + 1, i + 1
    end
  end
  -- A row without its closing `|` (or one still streaming).
  local rest = vim.trim(row:sub(start))
  if rest ~= '' then
    table.insert(cells, rest)
  end
  return cells, rest ~= ''
end

--- The delimiter row under the header: `|---|:--:|`.
local function is_rule(cells)
  if #cells == 0 then
    return false
  end
  for _, cell in ipairs(cells) do
    if not cell:match('^:?%-+:?$') then
      return false
    end
  end
  return true
end

-- ---------------------------------------------------------------------------
-- Shown text
-- ---------------------------------------------------------------------------

--- Replace `open`..text..`close` emphasis by its text, where the markers
--- count as markup: `before(char)` and `after(char)` tell whether the
--- characters around may stand there ('' at the start and end of the text).
local function unwrap(text, marker, before, after)
  local m = vim.pesc(marker)
  local first = vim.pesc(marker:sub(1, 1))
  local pattern = ('()%s([^%%s%s].-)%s()'):format(m, first, m)
  return (
    text:gsub(pattern, function(from, inner, to)
      if inner:match('%s$') or not before(text:sub(from - 1, from - 1)) or not after(text:sub(to, to)) then
        return nil
      end
      return inner
    end)
  )
end

local function not_word(char)
  return not char:match('[%w]')
end

local function any()
  return true
end

-- Entities Neovim's markdown highlighting shows as their character.
local entities = {
  ['&nbsp;'] = ' ',
  ['&ensp;'] = ' ',
  ['&emsp;'] = ' ',
  ['&lt;'] = '<',
  ['&gt;'] = '>',
  ['&amp;'] = '&',
  ['&quot;'] = '"',
}

--- A markdown cell as Neovim shows it with conceal (see the markdown_inline
--- highlights query): no emphasis or code markers, a link as its text, no
--- backslash before an escaped character.
local function shown_markdown(text)
  local saved = {}
  local function save(value)
    table.insert(saved, value)
    return '\1' .. #saved .. '\1'
  end
  -- Code first: its delimiters are hidden, its text is shown as it is.
  text = text:gsub('(`+)(.-)%1', function(_, code)
    return save(code)
  end)
  text = text:gsub('!?%[([^%]]*)%]%b()', '%1')
  text = text:gsub('%[([^%]]*)%]%[[^%]]*%]', '%1')
  text = text:gsub('\\(%p)', '%1')
  text = text:gsub('&%a+;', entities)
  text = unwrap(text, '**', any, any)
  text = unwrap(text, '~~', any, any)
  text = unwrap(text, '__', not_word, not_word)
  text = unwrap(text, '*', any, any)
  text = unwrap(text, '_', not_word, not_word)
  return (text:gsub('\1(%d+)\1', function(index)
    return saved[tonumber(index)]
  end))
end

--- Org's rules for emphasis markers: what may come before and after them.
local function org_before(char)
  return char == '' or char:match('[%s%-({\'"]') ~= nil
end
local function org_after(char)
  return char == '' or char:match('[%s%-%.,;:!%?\')}%["\\]') ~= nil
end

--- A markdown cell as Vim's regex syntax (runtime syntax/markdown.vim) shows
--- it: only emphasis markers are hidden (`concealends`), and only while
--- `g:markdown_syntax_conceal` isn't 0. Code, links and escapes stay.
local function shown_markdown_syntax(text)
  if vim.g.markdown_syntax_conceal == 0 then
    return text
  end
  text = unwrap(text, '**', any, any)
  text = unwrap(text, '~~', any, any)
  text = unwrap(text, '__', not_word, not_word)
  text = unwrap(text, '*', any, any)
  text = unwrap(text, '_', not_word, not_word)
  return text
end

--- Whether Org files hide emphasis markers (Org's `org-hide-emphasis-markers`).
local function org_hides_emphasis()
  local org = config.options.org
  return org ~= nil and org.hide_emphasis_markers == true
end

--- An org cell as it is shown: a link as its description (or target), and
--- emphasis without its markers when they are hidden.
local function shown_org(text)
  -- The escaped `|` of a cell (md_to_org writes `\vert{}`) shows as `|`.
  text = text:gsub('\\vert{}', '|')
  text = text:gsub('%[%[[^%]]*%]%[(.-)%]%]', '%1')
  text = text:gsub('%[%[(.-)%]%]', '%1')
  if org_hides_emphasis() then
    for _, marker in ipairs({ '*', '/', '_', '+', '=', '~' }) do
      text = unwrap(text, marker, org_before, org_after)
    end
  end
  return text
end

local function width(text, style)
  if vim.go.conceallevel > 0 then
    if style == 'org' then
      text = shown_org(text)
    elseif style == 'markdown_syntax' then
      text = shown_markdown_syntax(text)
    else
      text = shown_markdown(text)
    end
  end
  return vim.fn.strdisplaywidth(text)
end

-- ---------------------------------------------------------------------------
-- Formatting
-- ---------------------------------------------------------------------------

--- A number, as Org's `org-table-number-regexp` has it (the common forms).
local function is_number(text)
  return text:match('^[<>]?[-+^.0-9]*[0-9][-+^.0-9eEdDx()%%:]*$') ~= nil
end

local function pad(text, text_width, column_width, align)
  local space = column_width - text_width
  if align == 'right' then
    return (' '):rep(space) .. text
  elseif align == 'center' then
    local left = math.floor(space / 2)
    return (' '):rep(left) .. text .. (' '):rep(space - left)
  end
  return text .. (' '):rep(space)
end

-- While streaming, past this many rows a change of the column widths no
-- longer pads the rows above again: they stay as they were until the table
-- ends, when it is aligned once. Re-padding every row for every wider cell
-- made a long table quadratic.
local max_realign_rows = 100

--- A table received row by row (the converters while streaming, and
--- M.format): each row is split, converted and measured once when it comes,
--- the column widths and number counts are kept up to date, and the aligned
--- lines of earlier rows are reused as long as the layout stays.
---@class acp_agent.TableBuilder
---@field rows string[] The rows as they came, from their first `|`
local Builder = {}
Builder.__index = Builder

---@param opts { prefix: string, style: 'markdown'|'markdown_syntax'|'org', cell?: fun(text: string): string }
---@return acp_agent.TableBuilder
function M.builder(opts)
  return setmetatable({
    opts = opts,
    rows = {},
    -- Cells of every row; `measured[r]` their text and shown width (not for
    -- the delimiter row, row 2).
    parsed = {},
    measured = {},
    columns = 0,
    widths = {},
    numbers = {},
    filled = {},
    -- Aligned lines of rows 1..#rendered, for the layout `rendered_key`.
    rendered = {},
    rendered_key = nil,
    -- Rows above were kept with an older layout (see max_realign_rows).
    stale = false,
  }, Builder)
end

--- Add a finished row (from its first `|`).
function Builder:add(row)
  local cells = split(row)
  table.insert(self.rows, row)
  table.insert(self.parsed, cells)
  local r = #self.parsed
  for c = self.columns + 1, #cells do
    self.widths[c], self.numbers[c], self.filled[c] = 1, 0, 0
  end
  self.columns = math.max(self.columns, #cells)
  if r == 2 then
    return
  end
  local measured = {}
  for c, text in ipairs(cells) do
    if self.opts.cell then
      text = self.opts.cell(text)
    end
    local text_width = width(text, self.opts.style)
    measured[c] = { text = text, width = text_width }
    self.widths[c] = math.max(self.widths[c], text_width)
    if r > 1 and text ~= '' then
      self.filled[c] = self.filled[c] + 1
      self.numbers[c] = self.numbers[c] + (is_number(text) and 1 or 0)
    end
  end
  self.measured[r] = measured
end

--- Whether the rows are a table: a delimiter row under the first one.
function Builder:is_table()
  return #self.parsed >= 2 and is_rule(self.parsed[2])
end

--- Column widths and alignment (for M.format_row()).
---@return { widths: integer[], aligns: string[] }
function Builder:layout()
  -- Markdown keeps the alignment of the delimiter row (`:--`, `:-:`, `--:`).
  -- Org aligns as Org does: right when most cells of a column are numbers.
  local aligns = {}
  for c = 1, self.columns do
    if self.opts.style == 'org' then
      aligns[c] = self.filled[c] > 0 and self.numbers[c] / self.filled[c] > 0.5 and 'right' or nil
    else
      local rule = self.parsed[2][c] or '-'
      local left, right = rule:sub(1, 1) == ':', rule:sub(-1) == ':'
      aligns[c] = left and right and 'center' or right and 'right' or left and 'left' or nil
    end
  end
  return { widths = vim.list_slice(self.widths, 1, self.columns), aligns = aligns }
end

local function layout_key(layout, columns)
  local parts = {}
  for c = 1, columns do
    parts[c] = layout.widths[c] .. (layout.aligns[c] or '')
  end
  return table.concat(parts, ',')
end

local function render_row(self, r, layout)
  local opts = self.opts
  local parts = {}
  if r == 2 then
    for c = 1, self.columns do
      if opts.style == 'org' then
        parts[c] = ('-'):rep(layout.widths[c] + 2)
      else
        local align = layout.aligns[c]
        local left = (align == 'left' or align == 'center') and ':' or '-'
        local right = (align == 'right' or align == 'center') and ':' or '-'
        parts[c] = left .. ('-'):rep(layout.widths[c]) .. right
      end
    end
    return opts.prefix .. '|' .. table.concat(parts, opts.style == 'org' and '+' or '|') .. '|'
  end
  local measured = self.measured[r]
  for c = 1, self.columns do
    local cell = measured[c]
    parts[c] = pad(cell and cell.text or '', cell and cell.width or 0, layout.widths[c], layout.aligns[c])
  end
  return opts.prefix .. '| ' .. table.concat(parts, ' | ') .. ' |'
end

--- The rows as aligned lines (a new list), and the layout; nil when they
--- aren't a table. `streaming`: the table isn't finished, so past
--- `max_realign_rows` the rows above aren't padded again for a wider column.
---@return string[]? lines, table? layout
function Builder:render(streaming)
  if not self:is_table() then
    return nil
  end
  local layout = self:layout()
  local key = layout_key(layout, self.columns)
  if key ~= self.rendered_key or (self.stale and not streaming) then
    if streaming and self.rendered_key and #self.rendered > max_realign_rows then
      self.stale = true
    else
      self.rendered, self.stale = {}, false
    end
    self.rendered_key = key
  end
  for r = #self.rendered + 1, #self.parsed do
    self.rendered[r] = render_row(self, r, layout)
  end
  return vim.list_slice(self.rendered, 1, #self.rendered), layout
end

--- The rows of one table (markdown, as the agent wrote them) as aligned lines,
--- or nil when they aren't a table (no delimiter row under the first one).
---@param rows string[] Rows from their first `|`
--- Also returns the layout (column widths and alignment), for M.format_row().
---@param opts { prefix: string, style: 'markdown'|'markdown_syntax'|'org', cell?: fun(text: string): string }
---@return string[]? lines, table? layout
function M.format(rows, opts)
  local builder = M.builder(opts)
  for _, row in ipairs(rows) do
    builder:add(row)
  end
  return builder:render(false)
end

--- A row still arriving, laid out like the finished rows above it (`layout`
--- from M.format): every cell that has its closing `|` is padded to its
--- column, the cell still being written is shown as it is so far. So the row
--- doesn't move when it is finished, unless it is wider than its column.
---@param layout { widths: integer[], aligns: string[] }
---@param opts { prefix: string, style: 'markdown'|'markdown_syntax'|'org', cell?: fun(text: string): string }
---@return string
function M.format_row(row, layout, opts)
  local cells, open = split(row)
  local rest = open and table.remove(cells) or nil
  if #cells == 0 then
    return opts.prefix .. row
  end
  local parts = {}
  for c, text in ipairs(cells) do
    if opts.cell then
      text = opts.cell(text)
    end
    local text_width = width(text, opts.style)
    parts[c] = pad(text, text_width, math.max(layout.widths[c] or 0, text_width), layout.aligns[c])
  end
  local line = opts.prefix .. '| ' .. table.concat(parts, ' | ')
  if rest then
    -- Converted like any cell; half-written markup (`**b`) stays as it is.
    return line .. ' | ' .. (opts.cell and opts.cell(rest) or rest)
  end
  return line .. ' |'
end

return M
