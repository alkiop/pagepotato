-- Test-only KOReader user patch, pushed to /sdcard/potato/patches by android-smoke.sh.
-- Evaluates the Lua expression found in probe.lua (`system` is apps/margin/system)
-- inside the running app and writes the results, or the error, to probe.out.
local UIManager = require("ui/uimanager")
local Json = require("rapidjson")
local dir = "/sdcard/potato/"

local broadcast = UIManager.broadcastEvent
function UIManager:broadcastEvent(event)
    if event.handler == "onHomePressed" then
        local f = io.open(dir .. "home-pressed", "w")
        f:close()
    end
    return broadcast(self, event)
end

local function evaluate(source)
    local chunk, err = loadstring("local system = ...; return " .. source)
    if not chunk then return "SYNTAX " .. err end
    local function pack(...) return { n = select("#", ...), ... } end
    local results = pack(pcall(chunk, require("apps/margin/system")))
    if not results[1] then return "ERROR " .. tostring(results[2]) end
    local parts = {}
    for i = 2, math.max(2, results.n) do
        parts[i - 1] = results[i] == nil and "nil" or Json.encode(results[i])
    end
    return table.concat(parts, " ")
end

local function poll()
    local f = io.open(dir .. "probe.lua")
    if f then
        local source = f:read("*a")
        f:close()
        os.remove(dir .. "probe.lua")
        local out = io.open(dir .. "probe.tmp", "w")
        out:write(evaluate(source), "\n")
        out:close()
        os.rename(dir .. "probe.tmp", dir .. "probe.out")
    end
    UIManager:scheduleIn(0.3, poll)
end
UIManager:scheduleIn(0.3, poll)
