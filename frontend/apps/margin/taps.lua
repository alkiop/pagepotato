--[[--
Keeps Android from calling Potato "not responding" while it talks to the server.

Android gives up on an app that leaves a touch unread for five seconds. Our requests block, so between them
collect() reads what is waiting and keeps it for the event loop, which gets it as if it had just arrived.
]]

local taps = {}

--- input: KOReader's ffi/input_android. idle: the error it gives when nothing is waiting. Returns collect().
function taps.keep(input, idle)
    local wait = input.waitForEvent
    local held = {}
    input.waitForEvent = function(...)
        if held[1] then return true, table.remove(held, 1) end
        return wait(...)
    end
    return function()
        for _ = 1, 50 do -- a finger moving on the page must not keep us here
            local ok, events = wait(0, 0)
            if ok then table.insert(held, events) end
            if ok == nil or events == idle then return end
        end
    end
end

return taps
