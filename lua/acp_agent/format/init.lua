-- Session file formats: markdown (format/markdown.lua) and org
-- (format/org.lua). The interface below is what the rest of the plugin uses,
-- so another renderer can be added as a module with the same fields and
-- listed in `modules`.
--
-- A format module has:
--   name, ext, filetype
--   now()                          time for headers (`[2026-11-27 Fri 15:30]`)
--   headers                        default templates of the turn headers: `{ user, agent }`
--   heading(text)                  turn header line (`* You [...]`)
--   turn_pattern                   Lua pattern matching the default prompt headers
--   metadata_lines(fields)         file header for `{ { key, value }, ... }`
--   metadata_end(lines)            last line of the file header, or 0
--   metadata_read(lines)           header fields, nil when it isn't a session file
--   metadata_set(lines, key, value)  the header `lines` with one field replaced or added
--   metadata_remove(lines, key)    the header `lines` without that field
--   plan_block(plan, info)         plan lines for the top (`info`: first, revision, now)
--   plan_header(line)              `{ first, revision }` if `line` starts a plan block
--   plan_length(lines)             lines of the plan block starting at lines[1]
--   plan_body(lines)?              (markdown) the plan's text from the block's lines
--   decision(decision, title, suffix?), answer(question, answer), aside(text)
--   converter(opts?)               streaming converter of the agent's markdown:
--                                  :line(l), :preview(l), :finish() -> lines
--                                  (`opts.highlight`: the buffer's highlight mode)
--   convert(text, opts?)           the agent's markdown as lines (plans, replayed turns)
--   highlight(buf, mode)           (markdown) highlight a buffer, see format/markdown.lua
--
-- New sessions use the profile's `format`, else `config.options.format`.
-- Existing files use the format of their extension.

local config = require('acp_agent.config')

local M = {}

local modules = {
  markdown = 'acp_agent.format.markdown',
  org = 'acp_agent.format.org',
}

local by_ext = { md = 'markdown', org = 'org' }

--- A format module by name ('markdown' or 'org').
function M.get(name)
  return require(modules[name] or modules.markdown)
end

--- Format of new sessions of a profile: its own `format`, else the default.
function M.for_profile(profile_name)
  local profile = config.profile(profile_name)
  return M.get(profile and profile.format or config.options.format)
end

--- Format of an existing session file (by extension), nil for other files.
function M.for_file(file)
  local name = file and by_ext[file:match('%.(%w+)$') or '']
  return name and M.get(name) or nil
end

--- Extensions of session files, for globbing.
M.extensions = vim.tbl_keys(by_ext)

return M
