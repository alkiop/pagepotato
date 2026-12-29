--[[-- What the reader says, worked out without a page to show. ]]

local Format = {}

--- "8 min left in chapter", or the pages when the reading speed isn't known yet.
function Format.timeLeft(pages, seconds_per_page)
    if pages <= 0 then return "Last page in chapter" end
    if not seconds_per_page then
        return pages == 1 and "1 page left in chapter" or pages .. " pages left in chapter"
    end
    local minutes = Format.minutes(pages, seconds_per_page)
    if minutes < 60 then return minutes .. " min left in chapter" end
    return string.format("%d h %d min left in chapter", math.floor(minutes / 60), minutes % 60)
end

function Format.minutes(pages, seconds_per_page) return math.max(1, math.floor(pages * seconds_per_page / 60 + 0.5)) end

--- Rounded like Home does, but 100% only at the very end.
function Format.percent(fraction)
    fraction = math.max(0, math.min(1, fraction or 0))
    return (fraction < 1 and math.min(99, math.floor(fraction * 100 + 0.5)) or 100) .. "%"
end

--- Where the reader was on another device, as a sentence.
function Format.elsewhere(decision, here)
    if decision.reset then return "This book was set back to the start in BookOrbit." end
    local remote = decision.remote
    local device = remote.device_name or remote.device
    if not device or device == "" then device = "another device" end
    if device == "web" then device = "the web" end
    local percent = Format.percent(remote.percentage)
    if remote.percentage > here then return "You were further along on " .. device .. ": " .. percent .. "." end
    return "You last read this on " .. device .. ", at " .. percent .. "."
end

--- The first book after `book` in its series, from a list of that series.
function Format.nextInSeries(book, series)
    local at, best = tonumber(book.seriesIndex), nil
    if not at then return nil end
    for _, other in ipairs(series) do
        local index = tonumber(other.seriesIndex)
        if index and index > at and (not best or index < tonumber(best.seriesIndex)) then best = other end
    end
    return best
end

-- Characters no space follows, and those none goes before. Chinese and Japanese have no spaces at all.
local OPENING, CLOSING = {}, {}
for char in (" ([\"'-\u{201C}\u{2018}\u{2014}"):gmatch("[%z\1-\127\194-\244][\128-\191]*") do OPENING[char] = true end
for char in (" ,.;:!?)]\"'-\u{201D}\u{2019}\u{2014}\u{2026}"):gmatch("[%z\1-\127\194-\244][\128-\191]*") do CLOSING[char] = true end
local function spaced(char, set) return char and not set[char] and (char:byte() < 0xE3 or char:byte() > 0xED) end

--- The words before and after a search hit, set apart from it as on the page. The engines keep the
-- space between them, except where a paragraph starts and in PDFs.
function Format.around(before, after)
    before = (before or ""):gsub("%s+", " "):gsub("^ ", "")
    after = (after or ""):gsub("%s+", " "):gsub(" $", "")
    if spaced(before:match("[%z\1-\127\194-\244][\128-\191]*$"), OPENING) then before = before .. " " end
    if spaced(after:match("^[%z\1-\127\194-\244][\128-\191]*"), CLOSING) then after = " " .. after end
    return before, after
end

return Format
