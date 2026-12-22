--[[-- Reading goals: the streak, the year's books and hours, achievements. ]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local OverlapGroup = require("ui/widget/overlapgroup")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")

local Goals = kit.Screen:extend{ tab = "goals", title = "Goals" }

local WEEKDAYS = { "S", "M", "T", "W", "T", "F", "S" }
local MONTHS = { "J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D" }
local DAILY_STEP = 5
local SHELF = 12

-- Read once per visit or sync; the header's clock lays the page out every minute.
function Goals:setup() self.data = app.service.goals:summary() end
function Goals:update(refresh)
    self:setup()
    kit.Screen.update(self, refresh)
end

function Goals:action()
    return kit.pill("Edit goals", function() self:edit() end, { icon = "sliders", style = "small" })
end

-- The pill leaves no room for a long weekday and month together.
function Goals:subtitle() return (os.date("%a, %d %B"):gsub(" 0", " ")) end

local function plural(count, word) return count .. " " .. word .. (count == 1 and "" or "s") end

local function duration(minutes)
    local hours = math.floor(minutes / 60)
    if hours == 0 then return minutes .. " min" end
    return hours .. " h" .. (minutes % 60 > 0 and " " .. minutes % 60 .. " min" or "")
end

local function centered(w, h, widget) return CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, widget } end

--- Bold label left, a quiet fact on the right.
local function heading(width, label, fact)
    return kit.spread(width, kit.text(label, "strong"), kit.text(fact, "small"), theme.u(32))
end

local function dayCell(day, w, h, today)
    local line = theme.u(today and 2 or 1)
    return kit.outline(centered(w - 2 * line, h - 2 * line,
        kit.text(WEEKDAYS[day.weekday], "small", { color = day.read and theme.white })), {
        color = today and theme.brown or day.read and theme.green, background = day.read and theme.green,
        thickness = line, radius = theme.u(6),
    })
end

local function streakCard(data, width)
    local line, radius, pad, gap = theme.u(1), theme.u(12), theme.gap.m, theme.u(6)
    local left_w = theme.u(116)
    local right_w = width - left_w - 3 * line
    local inner = right_w - 2 * pad
    local cell = math.floor((inner - 6 * gap) / 7)
    local week = kit.row{}
    for i, day in ipairs(data.week) do
        if i > 1 then table.insert(week, kit.h(gap)) end
        table.insert(week, dayCell(day, cell, theme.u(32), i == 7))
    end
    local facts = kit.col{
        week,
        kit.v("m"),
        kit.text("Today " .. data.today .. " of " .. data.daily_goal .. " min", "small"),
        kit.v("xs"),
        kit.progress(inner, data.today / data.daily_goal, theme.brown, theme.u(12)),
        kit.v("s"),
        kit.text("Longest " .. plural(data.longest, "day"), "small"),
    }
    local height = facts:getSize().h + 2 * pad
    return kit.outline(kit.row{
        centered(left_w, height, kit.col{
            align = "center",
            kit.icon("flame", theme.u(26)),
            kit.text(tostring(data.streak), "title", { color = theme.maroon }),
            kit.text("day streak", "small"),
        }),
        kit.rule(line, theme.maroon, height),
        -- White over the tinted card, square on the left and rounded on the right.
        OverlapGroup:new{
            dimen = Geom:new{ w = right_w, h = height },
            FrameContainer:new{
                bordersize = 0, padding = 0, background = theme.white, radius = radius - line, kit.rect(right_w, height),
            },
            kit.rule(radius, theme.white, height),
            centered(right_w, height, facts),
        },
    }, { color = theme.maroon, background = theme.maroon_tint, thickness = line, radius = radius })
end

local function yearGoal(data, width)
    local label = data.year .. " reading goal"
    if not data.goal then
        return kit.col{
            heading(width, label, plural(data.finished, "book") .. " read"),
            kit.para("Tap Edit goals to set a yearly goal and watch your shelf fill up here.", "small", width),
        }
    end
    local content = kit.col{
        heading(width, label, data.finished .. " of " .. plural(data.goal, "book")),
        kit.v("xs"),
        kit.progress(width, data.finished / data.goal, theme.blue, theme.u(12)),
    }
    local gap = theme.u(8)
    local w = math.floor((width - (SHELF - 1) * gap) / SHELF)
    local shelf = kit.row{ align = "bottom" }
    for i = 1, math.min(SHELF, #data.shelf) do
        local book = data.shelf[i]
        if i > 1 then table.insert(shelf, kit.h(gap)) end
        table.insert(shelf, kit.cover(book, app.books:coverPath(book), w, math.floor(w * 1.5)))
    end
    if #shelf > 0 then
        table.insert(content, kit.v("m"))
        table.insert(content, shelf)
    end
    return content
end

local function timeRead(data, width, height)
    local w = math.floor((width - 11 * theme.u(10)) / 12)
    -- Rounded one by one, so the last bar ends on the margin.
    local function left(month) return math.floor((month - 1) * (width - w) / 11 + 0.5) end
    local head = heading(width, "Time read",
        duration(data.year_minutes) .. " this year · " .. duration(data.week_minutes) .. " this week")
    local label_h = theme.u(24)
    local room = height - head:getSize().h - label_h - theme.gap.m
    local most, line = math.max(1, unpack(data.months)), theme.u(1)
    local this_month = tonumber(os.date("%m"))
    local bars = kit.row{ align = "bottom" }
    for month, minutes in ipairs(data.months) do
        if month > 1 then table.insert(bars, kit.h(left(month) - left(month - 1) - w)) end
        local h = math.floor(room * minutes / most)
        table.insert(bars, kit.col{
            h > 4 * line and kit.outline(kit.rect(w - 2 * line, h - 2 * line), {
                background = theme.brown, thickness = line, radius = theme.u(2),
            }) or kit.rule(w, theme.secondary, line),
            centered(w, label_h, kit.text(MONTHS[month], month == this_month and "caption" or "small")),
        })
    end
    return kit.fill(height, head, bars)
end

local function achievements(data, width)
    local next_one, latest = data.next, data.latest
    local content = kit.col{ heading(width, "Achievements", data.earned .. " of " .. data.total .. " earned"), kit.v("s") }
    if not next_one and not latest then return content end
    table.insert(content, kit.card(width, function(inner)
        local size = theme.u(48)
        local badge = next_one and kit.row{
            kit.outline(centered(size, size, kit.text(tostring(next_one.threshold or ""), "small")),
                { color = theme.brown, radius = math.floor(size / 2) }),
            kit.h("m"),
        } or kit.h(0)
        local w = inner - badge:getSize().w
        local facts = kit.col{}
        if next_one then
            local count = next_one.threshold and kit.text(string.format(" · %d of %d", next_one.currentProgress or 0, next_one.threshold), "small")
                or kit.h(0)
            table.insert(facts, kit.row{ kit.text("Next: " .. next_one.name, "strong", { width = w - count:getSize().w }), count })
            if next_one.threshold then
                table.insert(facts, kit.v("xs"))
                table.insert(facts, kit.progress(w, (next_one.currentProgress or 0) / next_one.threshold, theme.blue, theme.u(12)))
            end
        end
        if latest then
            if next_one then table.insert(facts, kit.v("s")) end
            local month, day = (latest.awardedAt or ""):match("^%d+-(%d+)-(%d+)")
            local on = month and ", " .. tonumber(day) .. " " .. os.date("%b", os.time{ year = 2000, month = month, day = 1 }) or ""
            table.insert(facts, kit.text("Latest: " .. latest.name .. on, "small", { width = w }))
        end
        return kit.row{ badge, facts }
    end))
    return content
end

function Goals:build(width, height)
    local data = self.data
    if not data.goal and data.daily_goal == app.service.goals.DAILY_MINUTES and data.finished + data.year_minutes + data.longest == 0
            and (not data.achievements or data.achievements.earned == 0) then
        return kit.empty(width, height, "No goals. The potato approves.", {
            note = "Choose minutes a day or books a year, and your reading is counted here.",
            button = { "Set a goal", function() self:edit() end },
        })
    end
    local top = kit.col{ kit.v("s"), streakCard(data, width), kit.v("m"), yearGoal(data, width), kit.v("m") }
    local foot = kit.col{ kit.v("m"), data.achievements and achievements(data.achievements, width) or kit.v(0), kit.v("m") }
    if data.goal then app.books:fetchCovers(data.shelf, function() self:update() end) end
    local room = height - top:getSize().h - foot:getSize().h
    return kit.col{ top, timeRead(data, width, math.min(room, theme.u(220))), foot }
end

function Goals:edit()
    local daily, yearly = self.data.daily_goal, self.data.goal or 0
    -- shortcut: the bar ends at 100 books; a larger goal set on the web only stretches it.
    local most = math.max(100, yearly)
    kit.sheet(function(width, sheet)
        local function setting(label, value, slider)
            return kit.col{ kit.spread(width, kit.text(label, "strong"), kit.text(value, "body"), theme.touch), slider }
        end
        return kit.col{
            setting("Reading a day", duration(daily), kit.slider(width, daily / DAILY_STEP, 24, function(value)
                daily = math.max(1, value) * DAILY_STEP
                sheet:update()
            end)),
            kit.v("m"),
            setting("Books in " .. self.data.year, yearly > 0 and plural(yearly, "book") or "No goal",
                kit.slider(width, yearly, most, function(value)
                    yearly = value
                    sheet:update()
                end)),
            kit.v("l"),
            kit.spread(width, kit.h(0), kit.button("Save", function()
                sheet:onClose()
                self:saveGoals(daily, yearly)
            end)),
        }
    end)
end

function Goals:saveGoals(daily, yearly)
    local goals = app.service.goals
    goals:setDailyMinutes(daily)
    if yearly ~= (self.data.goal or 0) then
        local done, err = app:busy("Saving your goal", function() return goals:setYearlyGoal(yearly > 0 and yearly or nil) end)
        if not done then
            kit.ask(err.kind == "api_key" and "Your yearly goal wasn't saved. Potato's API key can only read; make one in BookOrbit that can also write."
                or "Your yearly goal wasn't saved. " .. app.explain(err), { { "OK" } })
        end
    end
    self:update()
end

return Goals
