local tables = require('acp_agent.format.table')

local function with_conceal(level, fn)
  local saved = vim.go.conceallevel
  vim.go.conceallevel = level
  local ok, err = pcall(fn)
  vim.go.conceallevel = saved
  assert(ok, err)
end

return {
  ['row splits prefix and row'] = function()
    t.eq({ '  ', '| a | b |' }, { tables.row('  | a | b |') })
    t.eq({}, { tables.row('no table') })
  end,
  ['markdown table aligned, raw widths without conceal'] = function()
    with_conceal(0, function()
      local lines = tables.format({ '| a | bb |', '|---|---|', '| ccc | d |' }, { prefix = '', style = 'markdown' })
      t.eq({ '| a   | bb |', '|-----|----|', '| ccc | d  |' }, lines)
    end)
  end,
  ['not a table without delimiter row'] = function()
    t.eq(nil, tables.format({ '| a | b |', '| c | d |' }, { prefix = '', style = 'markdown' }))
  end,
  ['tree-sitter widths hide code and link targets'] = function()
    with_conceal(2, function()
      local lines = tables.format(
        { '| a | b |', '|---|---|', '| `x` | [l](http://e.com) |' },
        { prefix = '', style = 'markdown' }
      )
      t.eq('| `x` | [l](http://e.com) |', lines[3])
    end)
  end,
  ['syntax widths hide only emphasis'] = function()
    with_conceal(2, function()
      local lines = tables.format(
        { '| a | b |', '|---|---|', '| **bo** | `c` |' },
        { prefix = '', style = 'markdown_syntax' }
      )
      t.eq('| a  | b   |', lines[1])
      t.eq('| **bo** | `c` |', lines[3])
    end)
  end,
  ['org table rule'] = function()
    with_conceal(0, function()
      local lines = tables.format({ '| a | 12 |', '|---|---|', '| bb | 3 |' }, { prefix = '', style = 'org' })
      t.eq({ '| a  | 12 |', '|----+----|', '| bb |  3 |' }, lines)
    end)
  end,
  ['org widths as org-lsp aligns: markers counted, links as their text'] = function()
    for _, level in ipairs({ 0, 2 }) do
      with_conceal(level, function()
        local lines = tables.format(
          { '| *bold* | x |', '|---|---|', '| [[https://a.b][ab]] | y |' },
          { prefix = '', style = 'org' }
        )
        t.eq({ '| *bold* | x |', '|--------+---|', '| [[https://a.b][ab]]     | y |' }, lines, level)
      end)
    end
  end,
}
