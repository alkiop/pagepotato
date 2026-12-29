local Format = require("apps/margin/reader/format")

describe("reader format", function()
    it("tells time left, or pages before the reading speed is known", function()
        assert.equals("1 page left in chapter", Format.timeLeft(1))
        assert.equals("12 pages left in chapter", Format.timeLeft(12))
        assert.equals("12 min left in chapter", Format.timeLeft(12, 60))
        assert.equals("1 h 5 min left in chapter", Format.timeLeft(65, 60))
        assert.equals("Last page in chapter", Format.timeLeft(0, 60))
    end)

    it("shows 100% only at the end", function()
        assert.equals("0%", Format.percent(nil))
        assert.equals("48%", Format.percent(0.4762))
        assert.equals("99%", Format.percent(0.999))
        assert.equals("100%", Format.percent(1))
    end)

    it("says where the reader was", function()
        local ahead = { remote = { percentage = 0.43, device = "iPhone" } }
        assert.equals("You were further along on iPhone: 43%.", Format.elsewhere(ahead, 0.1))
        assert.equals("You last read this on iPhone, at 43%.", Format.elsewhere(ahead, 0.5))
        assert.equals("You were further along on another device: 43%.",
            Format.elsewhere({ remote = { percentage = 0.43 } }, 0.1))
        assert.equals("This book was set back to the start in BookOrbit.", Format.elsewhere({ reset = true }, 0.5))
    end)

    it("finds the next book in a series", function()
        local one, two, three = { seriesIndex = 1 }, { seriesIndex = 2.5 }, { seriesIndex = 3 }
        assert.equals(two, Format.nextInSeries(one, { three, one, two, {} }))
        assert.is_nil(Format.nextInSeries(three, { one, two, three }))
        assert.is_nil(Format.nextInSeries({}, { one }))
    end)

    it("spaces a search hit as the page does", function()
        assert.are.same({ "thought ", ' "without' }, { Format.around("\n thought ", ' "without ') })
        assert.are.same({ "childhood. ", " today" }, { Format.around("childhood.", "today") }) -- a new paragraph, a PDF
        assert.are.same({ '"', ", said" }, { Format.around('"', ", said") })
        assert.are.same({ "\u{201C}", "\u{2019}s" }, { Format.around("\u{201C}", "\u{2019}s") })
        assert.are.same({ "\u{0440} ", " \u{0440}" }, { Format.around("\u{0440}", "\u{0440}") })
        assert.are.same({ "\u{543E}", "\u{732B}" }, { Format.around("\u{543E}", "\u{732B}") })
        assert.are.same({ "", "" }, { Format.around(nil, nil) })
    end)
end)

describe("reading defaults", function()
    it("picks the nearest level", function()
        local nearest = require("apps/margin/reader/defaults").nearest
        assert.equals(1, nearest({ 14, 16, 18 }, 3))
        assert.equals(2, nearest({ 14, 16, 18 }, 16.5))
        assert.equals(3, nearest({ 14, 16, 18 }, 90))
    end)
end)
