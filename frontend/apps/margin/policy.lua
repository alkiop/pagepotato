--[[--
When to use the connection (CLAUDE.md section 8). Small sync traffic is always
allowed; big downloads, covers and app updates wait for an unmetered network.
Pure functions, so the rules are the spec's to test.

"Metered" is what Android says about the active network, never "is it cellular".
]]

local Policy = {
    LARGE_BYTES = 10 * 1024 * 1024,
    SYNC_EVERY = 30 * 60,
    WAKE_GAP = 5 * 60, -- coming back from a system screen also counts as waking
    UPDATE_EVERY = 24 * 60 * 60,
}

-- A clock that was set back must not stop syncing until it catches up.
local function elapsed(last, now, gap)
    return not last or last > now or now - last >= gap
end

--- For the service's policy hook. info.size_bytes is nil when the server doesn't know it.
function Policy.allowDownload(info, metered, allow_large)
    if not metered or allow_large then return true end
    if info.size_bytes and info.size_bytes <= Policy.LARGE_BYTES then return true end
    return false, "Waiting for Wi-Fi"
end

--- trigger: "manual" | "wake" | "timer".
function Policy.shouldSync(trigger, last_sync, now, metered)
    if trigger == "manual" then return true end
    if trigger == "timer" then return not metered and elapsed(last_sync, now, Policy.SYNC_EVERY - 60) end
    return elapsed(last_sync, now, Policy.WAKE_GAP)
end

function Policy.shouldCheckUpdate(last_check, now, metered)
    return not metered and elapsed(last_check, now, Policy.UPDATE_EVERY)
end

return Policy
