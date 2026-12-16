-- agent_lsp's file index for `@path` completion: built in the background,
-- never blocking.
local lsp = require('acp_agent.lsp')

local function with_tree(fn)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(vim.fs.joinpath(dir, 'lua', 'plugin'), 'p')
  vim.fn.writefile({}, vim.fs.joinpath(dir, 'lua', 'plugin', 'init.lua'))
  vim.fn.writefile({}, vim.fs.joinpath(dir, 'README.md'))
  local ok, err = pcall(fn, dir)
  vim.fn.delete(dir, 'rf')
  assert(ok, err)
end

return {
  ['the index is built in the background'] = function()
    with_tree(function(dir)
      local index = lsp._index_of(dir)
      -- Right away: an empty index, still loading (nothing waited for).
      t.eq(true, index.loading)
      t.eq({}, index.paths)
      assert(vim.wait(5000, function()
        return not lsp._index_of(dir).loading
      end, 10))
      local paths = lsp._index_of(dir).paths
      table.sort(paths)
      t.eq({ 'README.md', 'lua/', 'lua/plugin/', 'lua/plugin/init.lua' }, paths)
    end)
  end,

  ['the fallback walk runs in slices and finds every file'] = function()
    with_tree(function(dir)
      local files = nil
      lsp._walk(dir, function(result)
        files = result
      end)
      assert(vim.wait(5000, function()
        return files ~= nil
      end, 10))
      table.sort(files)
      t.eq({ 'README.md', 'lua/plugin/init.lua' }, files)
    end)
  end,

  ['folders under the typed path end with a slash'] = function()
    with_tree(function(dir)
      local labels = vim.tbl_map(function(item)
        return item.label
      end, lsp._path_items(dir, 'lu'))
      t.eq('@lua/', labels[1])
    end)
  end,
}
