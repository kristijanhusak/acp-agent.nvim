-- Runs every tests/*_spec.lua. From the repo root:
--   nvim --headless --clean -l tests/run.lua
-- A spec file returns `{ ['name'] = function() ... end }`; use t.eq / assert.

vim.opt.rtp:prepend(vim.fn.getcwd())
-- No user configuration leaks in (org-lsp's config.toml, for one).
vim.env.XDG_CONFIG_HOME = vim.fn.tempname()
vim.env.ORG_LSP_CONFIG = nil

_G.t = {}
function t.eq(expected, actual, message)
  if not vim.deep_equal(expected, actual) then
    error(
      ('%sexpected %s\n   got %s'):format(
        message and (message .. ': ') or '',
        vim.inspect(expected),
        vim.inspect(actual)
      ),
      2
    )
  end
end

local failed, passed = 0, 0
local files = vim.fn.glob('tests/*_spec.lua', false, true)
table.sort(files)
for _, file in ipairs(files) do
  local specs = dofile(file)
  local names = vim.tbl_keys(specs)
  table.sort(names)
  for _, name in ipairs(names) do
    local ok, err = xpcall(specs[name], debug.traceback)
    if ok then
      passed = passed + 1
    else
      failed = failed + 1
      io.stdout:write(('FAIL %s: %s\n%s\n\n'):format(vim.fs.basename(file), name, err))
    end
  end
end
io.stdout:write(('%d passed, %d failed\n'):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
