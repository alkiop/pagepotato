describe("Margin taps", function()
    local IDLE, INTERRUPTED = 62, 4

    it("collects what is waiting and hands it on, in order, before anything newer", function()
        local queue = { { true, "down" }, { false, INTERRUPTED }, { true, "up" } }
        local input = { waitForEvent = function()
            local next_one = table.remove(queue, 1) or { false, IDLE }
            return next_one[1], next_one[2]
        end }
        local collect = require("apps/margin/taps").keep(input, IDLE)
        collect()
        table.insert(queue, { true, "later" })
        local got = {}
        for i = 1, 3 do got[i] = select(2, input.waitForEvent(1, 0)) end
        assert.are.same({ "down", "up", "later" }, got)
        assert.are.same({ false, IDLE }, { input.waitForEvent(1, 0) })
    end)

    it("doesn't wait for a finger that keeps moving, or for a broken input", function()
        local reads = 0
        local collect = require("apps/margin/taps").keep({ waitForEvent = function() reads = reads + 1 return true, {} end }, IDLE)
        collect()
        assert.are.equal(50, reads)
        require("apps/margin/taps").keep({ waitForEvent = function() end }, IDLE)()
    end)
end)
