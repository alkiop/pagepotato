--[[--
Reading goals: streak, minutes a day, books a year, achievements.

One dashboard answer (docs/bookorbit-api.md, 3.10) is kept in the store and
merged with the minutes this device counted itself, so the screen works offline
and today's reading shows before it is synced. Per day the larger count wins:
the server's includes this device's once synced. BookOrbit has no goal for
minutes a day; that one lives here.
]]

local Goals = {}
Goals.__index = Goals

Goals.DAILY_MINUTES = 30

function Goals.new(ctx)
    return setmetatable({ ctx = ctx }, Goals)
end

function Goals:state() return self.ctx.store:ns("goals") end

function Goals:save()
    self.ctx.store:markDirty()
    self.ctx.store:save()
end

--- Fetches what the server knows. Returns true, or nil and an Error (the last answer stays).
function Goals:refresh()
    local body, err = self.ctx.catalog:dashboard()
    if not body then return nil, err end
    local shelf = {}
    for i, book in ipairs(body.finishedThisYear or {}) do
        shelf[i] = { id = book.id, title = book.title, authors = book.authors, hasCover = book.hasCover }
    end
    self:state().server = {
        at = self.ctx.clock.now(), streak = body.readingStreak, goal = body.readingGoal,
        year = body.readingYear, achievements = body.achievements, shelf = shelf,
    }
    self:save()
    return true
end

function Goals:dailyMinutes() return self:state().daily_minutes or Goals.DAILY_MINUTES end

function Goals:setDailyMinutes(minutes)
    self:state().daily_minutes = minutes
    self:save()
end

--- Sets the books-a-year goal on the server; nil clears it.
-- The server replaces dashboardConfig as a whole, so the rest of it (the web
-- dashboard's widgets and libraries) is read first and sent back unchanged.
function Goals:setYearlyGoal(books)
    local http = self.ctx.http
    local user, err = http:call("GET", "/auth/me", { auth = "key" })
    if not user then return nil, err end
    local config = user.settings and user.settings.dashboardConfig or {}
    config.readingGoal = books or self.ctx.json.null
    local done
    done, err = http:call("PATCH", "/users/me/settings", { auth = "key", body = { settings = { dashboardConfig = config } } })
    if not done then return nil, err end
    local server = self:state().server
    if server and server.goal then server.goal.goalBooks = books end
    self:save()
    return true
end

--- Everything the Goals screen shows, from what is already here.
-- week holds the seven days up to today, months the twelve of this year.
function Goals:summary()
    local now = self.ctx.clock.now()
    local today = os.date("*t", now)
    local server = self:state().server or {}
    local function day(month, offset)
        return os.time{ year = today.year, month = month, day = offset, hour = 12 }
    end
    local function key(at) return os.date("%Y-%m-%d", at) end

    local minutes, read = {}, {}
    if server.year then
        local year, month, first = server.year.startDate:match("(%d+)-(%d+)-(%d+)")
        for i, count in ipairs(server.year.minutes) do
            minutes[key(os.time{ year = year, month = month, day = first + i - 1, hour = 12 })] = count
        end
    end
    for date, count in pairs(self.ctx.local_minutes and self.ctx.local_minutes(day(1, 1 - 7)) or {}) do
        minutes[date] = math.max(minutes[date] or 0, count)
    end
    for date, count in pairs(minutes) do read[date] = count > 0 or nil end
    -- The server also counts days with less than half a minute.
    local fetched = server.at and os.date("*t", server.at)
    for i, was_read in ipairs(server.streak and server.streak.lastSevenDays or {}) do
        if was_read then
            read[key(os.time{ year = fetched.year, month = fetched.month, day = fetched.day - 7 + i, hour = 12 })] = true
        end
    end

    local out = {
        week = {}, months = {}, week_minutes = 0, year_minutes = 0, year = today.year,
        daily_goal = self:dailyMinutes(), achievements = server.achievements, shelf = {}, finished = 0,
    }
    for i = 1, 7 do
        local at = day(today.month, today.day - 7 + i)
        out.week[i] = { read = read[key(at)] == true, weekday = tonumber(os.date("%w", at)) + 1 }
        out.week_minutes = out.week_minutes + (minutes[key(at)] or 0)
    end
    for month = 1, 12 do out.months[month] = 0 end
    for date, count in pairs(minutes) do
        local year, month = date:match("(%d+)-(%d+)")
        if tonumber(year) == today.year then
            out.months[tonumber(month)] = out.months[tonumber(month)] + count
            out.year_minutes = out.year_minutes + count
        end
    end
    out.today = minutes[key(now)] or 0

    -- A day without reading only breaks the streak once it is over.
    local streak, offset = 0, read[key(now)] and 0 or 1
    while read[key(day(today.month, today.day - offset - streak))] do streak = streak + 1 end
    if server.streak and key(server.at) == key(now) then streak = math.max(streak, server.streak.currentStreak or 0) end
    out.streak = streak
    out.longest = math.max(streak, server.streak and server.streak.longestStreak or 0)

    if server.goal then
        out.goal = server.goal.goalBooks
        if server.goal.year == today.year then
            out.finished, out.shelf = server.goal.completedBooks or 0, server.shelf or {}
        end
    end
    return out
end

return Goals
