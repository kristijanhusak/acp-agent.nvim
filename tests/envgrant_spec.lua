local envgrant = require('acp_agent.envgrant')

return {
  ['files of Neovim processes that are gone are removed, others kept'] = function()
    local dir = vim.fs.dirname(envgrant.file({ key = 1 }))
    vim.fn.mkdir(dir, 'p', tonumber('700', 8))
    -- The pid of a process that just exited.
    local dead = vim.system({ 'true' })
    local dead_pid = dead.pid
    dead:wait()
    local stale = vim.fs.joinpath(dir, ('%d-1.sh'):format(dead_pid))
    local ours = vim.fs.joinpath(dir, ('%d-99.sh'):format(vim.fn.getpid()))
    -- PID 1 is always alive (and another user's: EPERM counts as alive).
    local other = vim.fs.joinpath(dir, '1-1.sh')
    local unrelated = vim.fs.joinpath(dir, 'notes.txt')
    for _, path in ipairs({ stale, ours, other, unrelated }) do
      vim.fn.writefile({ "export TOKEN='x'" }, path)
    end

    envgrant._reset_cleaned()
    envgrant.clean_stale()
    t.eq(0, vim.fn.filereadable(stale), 'dead process: removed')
    t.eq(1, vim.fn.filereadable(ours), 'this Neovim: kept')
    t.eq(1, vim.fn.filereadable(other), 'live process: kept')
    t.eq(1, vim.fn.filereadable(unrelated), 'not a grant file: kept')
    t.eq(0, envgrant.clean_stale(), 'once per Neovim')

    for _, path in ipairs({ ours, other, unrelated }) do
      vim.uv.fs_unlink(path)
    end
  end,
}
