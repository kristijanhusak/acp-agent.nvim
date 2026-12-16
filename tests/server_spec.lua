-- MCP server connection limits: a client without the token can't hold a
-- connection open, or lock the agent out.
local server = require('acp_agent.mcp.server')

local key = 4242

--- A TCP client to the server: `{ tcp, data, closed }`, `data` gathers what
--- the server sends, `closed` turns true when it closes the connection.
local function connect()
  local port = tonumber(server.url(key):match(':(%d+)/'))
  local conn = { tcp = vim.uv.new_tcp(), data = '', closed = false, connected = false }
  conn.tcp:connect('127.0.0.1', port, function(err)
    assert(not err, err)
    conn.connected = true
    conn.tcp:read_start(function(_, chunk)
      if chunk then
        conn.data = conn.data .. chunk
      else
        conn.closed = true
      end
    end)
  end)
  assert(vim.wait(1000, function()
    return conn.connected
  end, 5))
  return conn
end

local function request(body)
  return ('POST /mcp/%d HTTP/1.1\r\nAuthorization: Bearer %s\r\nContent-Length: %d\r\n\r\n%s'):format(
    key,
    server.token(key),
    #body,
    body
  )
end

local function ping(id)
  return request(vim.json.encode({ jsonrpc = '2.0', id = id, method = 'ping' }))
end

local function cleanup(conns)
  for _, conn in ipairs(conns) do
    if not conn.tcp:is_closing() then
      conn.tcp:close()
    end
  end
  vim.wait(200, function()
    local counts = server._counts()
    return counts.authenticated == 0 and counts.unauthenticated == 0
  end, 10)
end

return {
  ['trickling bytes without a head is closed at the deadline'] = function()
    server._set_limits({ head_timeout_ms = 300 })
    local conn = connect()
    local timer = vim.uv.new_timer()
    -- One byte every 50 ms: the old idle timeout restarted on every byte.
    timer:start(0, 50, function()
      if not conn.tcp:is_closing() then
        conn.tcp:write('P')
      end
    end)
    local closed = vim.wait(2000, function()
      return conn.closed
    end, 10)
    timer:stop()
    timer:close()
    t.eq(true, closed, 'closed despite the trickle')
    cleanup({ conn })
    server._set_limits({ head_timeout_ms = 10000 })
  end,

  ['a full set of waiting connections gives way to a new one'] = function()
    server._set_limits({ max_unauthenticated = 2 })
    local first, second = connect(), connect()
    local third = connect()
    t.eq(
      true,
      vim.wait(1000, function()
        return first.closed
      end, 10),
      'oldest closed'
    )
    -- The newest is the agent: it still gets its answer.
    third.tcp:write(ping(1))
    t.eq(
      true,
      vim.wait(1000, function()
        return third.data:find('"id":1', 1, true) ~= nil
      end, 10)
    )
    t.eq(false, second.closed)
    cleanup({ first, second, third })
    server._set_limits({ max_unauthenticated = 64 })
  end,

  ['an authenticated connection outlives the head deadline'] = function()
    server._set_limits({ head_timeout_ms = 200 })
    local conn = connect()
    conn.tcp:write(ping(1))
    assert(vim.wait(1000, function()
      return conn.data:find('"id":1', 1, true) ~= nil
    end, 10))
    vim.wait(400, function()
      return conn.closed
    end, 10)
    t.eq(false, conn.closed, 'still open past the deadline')
    conn.tcp:write(ping(2))
    t.eq(
      true,
      vim.wait(1000, function()
        return conn.data:find('"id":2', 1, true) ~= nil
      end, 10)
    )
    t.eq(1, server._counts().authenticated)
    cleanup({ conn })
    server._set_limits({ head_timeout_ms = 10000 })
  end,

  ['a wrong token is refused'] = function()
    local conn = connect()
    conn.tcp:write(('POST /mcp/%d HTTP/1.1\r\nAuthorization: Bearer nope\r\nContent-Length: 0\r\n\r\n'):format(key))
    assert(vim.wait(1000, function()
      return conn.closed
    end, 10))
    assert(conn.data:find('401', 1, true), conn.data)
    cleanup({ conn })
  end,
}
