-- luacheck: std +busted
local Build = require("helpers/build")
local FakeTransport = require("helpers/fake_transport")

describe("Margin BookOrbit goals", function()
    local DASHBOARD = "/api/v1/koreader/plugin/catalog/dashboard"
    local fake, svc, env, answer

    before_each(function()
        fake = Build.withCapabilities(FakeTransport.new())
        svc, env = Build.service({ transport = fake }) -- it is 2026-12-18, a Friday
        answer = {
            readingGoal = { goalBooks = 24, completedBooks = 16, year = 2026 },
            readingStreak = { currentStreak = 2, longestStreak = 9, lastSevenDays = { false, false, false, false, true, true, false } },
            readingYear = { startDate = "2025-12-13", minutes = {} },
        }
        for i = 1, 371 do answer.readingYear.minutes[i] = 0 end
        answer.readingYear.minutes[1] = 500 -- last year's
        answer.readingYear.minutes[20] = 60 -- 1 January
        answer.readingYear.minutes[369], answer.readingYear.minutes[370] = 10, 25
        fake:on("GET", DASHBOARD, function() return { status = 200, body = answer } end)
    end)

    it("has sensible answers before the first sync", function()
        local goals = svc.goals:summary()
        assert.are.same({ 0, 0, 0, 0, 30 }, { goals.streak, goals.longest, goals.today, goals.year_minutes, goals.daily_goal })
        assert.are.equal(7, #goals.week)
        assert.is_nil(goals.goal)
    end)

    it("adds up the server's year", function()
        assert(svc.goals:refresh())
        local goals = svc.goals:summary()
        assert.are.same({ 2, 9 }, { goals.streak, goals.longest }) -- today is not over yet
        assert.are.same({ 60, 35, 95 }, { goals.months[1], goals.months[12], goals.year_minutes })
        assert.are.equal(35, goals.week_minutes)
        assert.are.same({ read = true, weekday = 5 }, goals.week[6])
        assert.are.same({ read = false, weekday = 6 }, goals.week[7])
        assert.are.same({ 24, 16 }, { goals.goal, goals.finished })
    end)

    it("counts this device's reading before it is synced, without counting it twice", function()
        assert(svc.goals:refresh())
        svc.ctx.local_minutes = function() return { ["2026-12-17"] = 20, ["2026-12-18"] = 12 } end
        local goals = svc.goals:summary()
        assert.are.same({ 3, 12, 47 }, { goals.streak, goals.today, goals.week_minutes })
    end)

    it("moves on with the days while offline", function()
        assert(svc.goals:refresh())
        env.clock.advance(3 * 86400)
        assert.are.same({ 0, 9 }, { svc.goals:summary().streak, svc.goals:summary().longest })
        env.clock.advance(14 * 86400) -- into 2027
        local goals = svc.goals:summary()
        assert.are.same({ 2027, 0, 0, 24 }, { goals.year, goals.finished, goals.year_minutes, goals.goal })
    end)

    it("keeps the rest of the reader's dashboard settings when the yearly goal changes", function()
        assert(svc.goals:refresh())
        fake:on("GET", "/api/v1/auth/me", function()
            return { status = 200, body = { settings = { theme = "dark", dashboardConfig = { libraryIds = { 2 }, readingGoal = 24 } } } }
        end)
        fake:on("PATCH", "/api/v1/users/me/settings", function() return { status = 200, body = {} } end)
        assert(svc.goals:setYearlyGoal(30))
        assert.are.same({ settings = { dashboardConfig = { libraryIds = { 2 }, readingGoal = 30 } } }, fake:last().body)
        assert.are.equal(30, svc.goals:summary().goal)
        assert(svc.goals:setYearlyGoal(nil)) -- sent as null: without it an otherwise empty config would become a list
        assert.is_nil(fake:last().body.settings.dashboardConfig.readingGoal)
        assert.is_nil(svc.goals:summary().goal)
    end)

    it("leaves the goal alone when the key may only read", function()
        assert(svc.goals:refresh())
        fake:on("GET", "/api/v1/auth/me", function() return { status = 200, body = { settings = {} } } end)
        fake:on("PATCH", "/api/v1/users/me/settings", function()
            return { status = 403, body = { errorCode = "API_KEY_READ_ONLY", message = "This API key is read-only" } }
        end)
        assert.are.equal("api_key", select(2, svc.goals:setYearlyGoal(30)).kind)
        assert.are.equal(24, svc.goals:summary().goal)
    end)
end)
