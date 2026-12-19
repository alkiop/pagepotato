--[[--
Opt-in M1 device check against a real BookOrbit server. Off unless the tester
creates the files described in docs/m1-device-test.md. Read-mostly: it downloads
one book and round-trips that book's reading position; it never creates or
changes a KOReader sync credential and never files a request.

Run from a KOReader user patch: require("apps/margin/bookorbit/device_test").schedule()
]]

local DeviceTest = {}

local function step(report, name, fn)
    local ok, result, err = pcall(fn)
    local line
    if not ok then
        line = "FAIL " .. name .. ": " .. tostring(result)
    elseif result == nil or result == false then
        line = "FAIL " .. name .. ": " .. tostring(err)
    else
        line = "ok   " .. name .. (type(result) == "string" and (": " .. result) or "")
    end
    table.insert(report, line)
    return ok and result
end

function DeviceTest.run()
    local DataStorage = require("datastorage")
    local dir = DataStorage:getDataDir() .. "/margin-m1-test"
    -- credentials.lua: return { server = "https://...", api_key = "bok_...", ko_username = "...", ko_password = "..." }
    local chunk = loadfile(dir .. "/credentials.lua")
    if not chunk then return nil, "no " .. dir .. "/credentials.lua, nothing to do" end
    local creds = chunk()
    local svc = require("apps/margin/bookorbit/koreader_adapter").newService({ download_dir = dir .. "/books" })
    local report = {}
    step(report, "server address", function() return svc:setServer(creds.server) end)
    step(report, "credentials", function()
        return svc:setCredentials({ api_key = creds.api_key, ko_username = creds.ko_username, ko_password = creds.ko_password })
    end)
    local check = svc.auth:validateAll()
    step(report, "API key (" .. tostring(check.key and check.key.name) .. ")", function() return check.key ~= nil, check.key_error end)
    step(report, "KOReader sync login", function() return check.koreader ~= nil, check.koreader_error end)
    step(report, "server capabilities", function() return check.server_error == nil, check.server_error end)
    local page = step(report, "catalogue", function() return svc.catalog:books({ limit = 5 }) end)
    local first = page and page.items and page.items[1]
    local downloaded = first and step(report, "download book " .. tostring(first.id), function()
        local result, err = svc.delivery:downloadBook(first.id)
        return result and ("verified " .. result.size .. " bytes") or nil, err
    end)
    if downloaded then
        local hash = svc.delivery:byBook(first.id).hash
        step(report, "progress round trip", function()
            local before, fetch_err = svc.progress:fetch(hash)
            if not before then return nil, fetch_err end
            -- Never invent a position: with nothing on the server there is nothing safe to write back.
            if not before.has_remote then return "SKIPPED push, server has no progress for this book" end
            -- Writes back what the server already holds, so the real position is untouched.
            local pushed, err = svc.progress:push(hash, before.percentage, before.progress, before.timestamp)
            return pushed and "same position pushed back" or nil, err
        end)
    end
    step(report, "request list", function() return svc.requests:list({ limit = 5 }) end)
    local out = io.open(dir .. "/report.txt", "w")
    if out then out:write(table.concat(report, "\n"), "\n") out:close() end
    return report
end

--- Runs the check once the UI is up and shows the result in a plain message.
function DeviceTest.schedule()
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(5, function()
        local report, err = DeviceTest.run()
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{ text = report and table.concat(report, "\n") or err })
    end)
end

return DeviceTest
