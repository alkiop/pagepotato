-- Starts tools/margin/mock-bookorbit/server.py on a free port for the
-- integration specs. stop() kills it.
local MockServer = {}

function MockServer.start()
    local handle = assert(io.popen("echo $$; exec python3 tools/margin/mock-bookorbit/server.py --port 0", "r"))
    local pid = tonumber(handle:read("*l"))
    local port = tonumber(handle:read("*l"))
    assert(pid and port, "mock server did not start")
    local server = { url = "http://127.0.0.1:" .. port, pid = pid }
    function server.stop() os.execute("kill " .. pid .. " 2>/dev/null"); handle:close() end
    function server.control(method, path, body)
        local socket_http = require("socket.http")
        local ltn12 = require("ltn12")
        local json = require("cjson")
        local payload = body and json.encode(body) or "{}"
        local chunks = {}
        socket_http.request({
            url = server.url .. "/__mock/" .. path, method = method,
            headers = { ["content-length"] = #payload, ["content-type"] = "application/json" },
            source = ltn12.source.string(payload), sink = ltn12.sink.table(chunks),
        })
        return json.decode(table.concat(chunks))
    end
    return server
end

return MockServer
