local md = require('acp_agent.format.markdown')
local org = require('acp_agent.format.org')
local md_to_org = require('acp_agent.format.md_to_org')

local function stream(converter, text)
  local out = {}
  for _, line in ipairs(vim.split(text, '\n', { plain = true })) do
    vim.list_extend(out, converter:line(line))
  end
  return vim.list_extend(out, converter:finish())
end

return {
  ['md_to_org inline and blocks'] = function()
    t.eq(
      { '** Title', '*b* /i/ ~c~ [[http://x][t]]', '- item', '#+begin_src lua', 'x = 1', '#+end_src' },
      md_to_org.convert('# Title\n**b** *i* `c` [t](http://x)\n* item\n```lua\nx = 1\n```')
    )
  end,
  ['md_to_org leaves snake_case and math alone'] = function()
    t.eq({ 'snake_case_name 2*3*4' }, md_to_org.convert('snake_case_name 2*3*4'))
  end,
  ['org metadata round trip'] = function()
    local lines = org.metadata_lines({ { 'title', 'T' }, { 'session_id', 'abc' } })
    t.eq('abc', org.metadata_read(lines).session_id)
    lines = org.metadata_set(lines, 'title', 'New')
    t.eq('New', org.metadata_read(lines).title)
  end,
  ['markdown metadata round trip'] = function()
    local lines = md.metadata_lines({ { 'title', 'T' }, { 'session_id', 'abc' } })
    t.eq('---', lines[1])
    t.eq('abc', md.metadata_read(lines).session_id)
    lines = md.metadata_set(lines, 'title', 'New')
    t.eq('New', md.metadata_read(lines).title)
    t.eq(nil, md.metadata_read({ '# not a session' }))
  end,
  ['markdown plan block round trip'] = function()
    local block = md.plan_block('# P\n1. step', { first = '2026-12-01 10:00', revision = 2, now = '2026-12-01 11:00' })
    local header = md.plan_header(block[1])
    t.eq({ first = '2026-12-01 10:00', revision = 2 }, header)
    t.eq(#block, md.plan_length(vim.list_extend(vim.deepcopy(block), { '', '## You' })))
    t.eq({ '', '# P', '1. step' }, md.plan_body(vim.list_slice(block, 2)))
  end,
  ['markdown converter keeps text, leaves code blocks alone'] = function()
    local text = 'hi\n```\n| a | b |\n|---|---|\n```\nbye'
    t.eq(vim.split(text, '\n'), stream(md.converter(), text))
  end,
  ['markdown converter preview does not change state'] = function()
    local c = md.converter()
    c:line('| a | b |')
    c:preview('|---|')
    t.eq(1, #c.table.builder.rows)
  end,
  ['previews leave the converter as it was, markdown and org'] = function()
    for _, new in ipairs({ md.converter, md_to_org.new }) do
      local c = new()
      c:line('| a | b |')
      c:line('|---|---|')
      c:line('| 1 | 2 |')
      local widths = vim.deepcopy(c.table.builder.widths)
      c:preview('| a much wider cell | x |')
      c:preview('not a row')
      t.eq(3, #c.table.builder.rows)
      t.eq(widths, c.table.builder.widths)
    end
  end,
  ['streaming with previews gives the same table as converting at once'] = function()
    -- 150 rows, a column that grows now and then: past 100 rows the stream
    -- keeps the rows above as they were, and aligns them all at the end.
    local rows = { '| n | name |', '|---|---|' }
    for i = 1, 150 do
      table.insert(rows, ('| %d | %s |'):format(i, ('x'):rep(i % 37 == 0 and math.floor(i / 10) or 3)))
    end
    local text = table.concat(rows, '\n') .. '\nafter'
    for _, case in ipairs({ { md.converter, md.convert }, { md_to_org.new, md_to_org.convert } }) do
      local c = case[1]()
      local out = {}
      for _, line in ipairs(vim.split(text, '\n', { plain = true })) do
        -- Previews of the line as it arrives, as Chat:flush_text() makes them.
        c:preview(line:sub(1, math.floor(#line / 2)))
        c:preview(line)
        vim.list_extend(out, c:line(line))
      end
      vim.list_extend(out, c:finish())
      t.eq(case[2](text), out)
    end
  end,
  ['a long streaming table keeps its rows above until it ends'] = function()
    local tables = require('acp_agent.format.table')
    local builder = tables.builder({ prefix = '', style = 'markdown' })
    builder:add('| a |')
    builder:add('|---|')
    for _ = 1, 120 do
      builder:add('| x |')
    end
    local before = builder:render(true)
    builder:add('| wider |')
    local streaming = builder:render(true)
    t.eq(before[3], streaming[3], 'row above not padded again while streaming')
    t.eq('| wider |', streaming[#streaming])
    local done = builder:render(false)
    t.eq('| x     |', done[3], 'aligned once the table ends')
    local rows = vim.list_extend({ '| a |', '|---|' }, vim.split(('| x |\n'):rep(120), '\n', { trimempty = true }))
    table.insert(rows, '| wider |')
    t.eq(tables.format(rows, { prefix = '', style = 'markdown' }), done)
  end,
  ['turn pattern matches headings'] = function()
    assert(md.heading('You · ' .. md.now()):match(md.turn_pattern))
    assert(org.heading('You ' .. org.now()):match(org.turn_pattern))
  end,
}
