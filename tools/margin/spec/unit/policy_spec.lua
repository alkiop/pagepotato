-- luacheck: std +busted
local Policy = require("apps/margin/policy")

describe("Margin connectivity policy", function()
    local MB = 1024 * 1024

    it("holds back only large downloads, only on metered networks", function()
        assert.is_true(Policy.allowDownload({ size_bytes = 80 * MB }, false))
        assert.is_true(Policy.allowDownload({ size_bytes = 10 * MB }, true))
        assert.are.same({ false, "Waiting for Wi-Fi" }, { Policy.allowDownload({ size_bytes = 10 * MB + 1 }, true) })
        assert.is_false((Policy.allowDownload({}, true))) -- size unknown
        assert.is_true(Policy.allowDownload({ size_bytes = 80 * MB }, true, true))
    end)

    it("syncs on wake anywhere, on the timer only when unmetered", function()
        local now = 1000000
        assert.is_true(Policy.shouldSync("manual", now, now, true))
        assert.is_true(Policy.shouldSync("wake", nil, now, true))
        assert.is_false(Policy.shouldSync("wake", now - 60, now, false))
        assert.is_true(Policy.shouldSync("wake", now - 300, now, true))
        assert.is_true(Policy.shouldSync("timer", now - 1800, now, false))
        assert.is_false(Policy.shouldSync("timer", now - 1800, now, true))
        assert.is_false(Policy.shouldSync("timer", now - 600, now, false))
        assert.is_true(Policy.shouldSync("timer", now + 86400, now, false)) -- clock set back
    end)

    it("checks for updates once a day, never on metered networks", function()
        local now = 1000000
        assert.is_true(Policy.shouldCheckUpdate(nil, now, false))
        assert.is_false(Policy.shouldCheckUpdate(nil, now, true))
        assert.is_false(Policy.shouldCheckUpdate(now - 86399, now, false))
        assert.is_true(Policy.shouldCheckUpdate(now - 86400, now, false))
    end)
end)
