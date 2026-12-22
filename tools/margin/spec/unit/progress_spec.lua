-- luacheck: std +busted
local Build = require("helpers/build")
local FakeTransport = require("helpers/fake_transport")

local HASH = string.rep("ab", 16)

describe("Margin BookOrbit progress", function()
    local fake, svc, env, remote

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        remote = nil
        fake:on("GET", "/api/v1/koreader/syncs/progress/(%x+)", function()
            return { status = 200, body = remote or {} }
        end)
        fake:on("PUT", "/api/v1/koreader/syncs/progress", function(req)
            remote = {
                document = req.body.document, percentage = req.body.percentage, progress = req.body.progress,
                device = req.body.device, device_id = req.body.device_id, timestamp = req.body.timestamp,
            }
            return { status = 200, body = { document = req.body.document, timestamp = req.body.timestamp } }
        end)
        svc, env = Build.service({ transport = fake })
    end)

    it("reports no remote position for an unknown book ({} answer)", function()
        local decision = assert(svc.progress:check(HASH, { percentage = 0.1 }))
        assert.are.equal("none", decision.action)
        assert.are.equal("no_remote", decision.reason)
    end)

    it("offers to jump when another device is further and newer", function()
        remote = { percentage = 0.62, progress = "/body/DocFragment[9]", device = "iPhone", device_id = "ios-1", timestamp = env.clock.t + 50 }
        local decision = assert(svc.progress:check(HASH, { percentage = 0.4, progress = "/body/DocFragment[5]", last_change = env.clock.t }))
        assert.are.equal("prompt", decision.action)
        assert.is_true(decision.newer)
        assert.are.equal("remote_newer", decision.reason)
        assert.are.equal("iPhone", decision.remote.device)
    end)

    it("flags an older remote position as behind", function()
        remote = { percentage = 0.2, progress = "/x", device = "iPhone", device_id = "ios-1", timestamp = env.clock.t - 500 }
        local decision = assert(svc.progress:check(HASH, { percentage = 0.4, progress = "/y", last_change = env.clock.t, compared_since_open = true }))
        assert.are.equal("prompt", decision.action)
        assert.is_false(decision.newer)
    end)

    it("treats a further remote position as newer before the first comparison since open", function()
        remote = { percentage = 0.8, progress = "/x", device = "iPhone", device_id = "ios-1", timestamp = env.clock.t - 500 }
        local decision = assert(svc.progress:check(HASH, { percentage = 0.4, progress = "/y", last_change = env.clock.t }))
        assert.is_true(decision.newer)
    end)

    it("ignores its own last upload and the same place", function()
        remote = { percentage = 0.5, progress = "/x", device = "Test Boox", device_id = svc:device().id, timestamp = env.clock.t }
        assert.are.equal("own_device", svc.progress:check(HASH, { percentage = 0.4, last_change = env.clock.t - 10 }).reason)
        remote = { percentage = 0.5, progress = "/x", device = "iPhone", device_id = "ios-1", timestamp = env.clock.t }
        assert.are.equal("same_place", svc.progress:check(HASH, { percentage = 0.5, progress = "/z" }).reason)
        remote = { percentage = 0.501, device = "web", device_id = "w", timestamp = env.clock.t }
        assert.are.equal("same_place", svc.progress:check(HASH, { percentage = 0.5, page_count = 300 }).reason)
    end)

    it("treats a web reset as authoritative", function()
        remote = { percentage = 0, progress = "/body/DocFragment[1]/body", device = "web", device_id = "bookorbit-web", timestamp = env.clock.t - 1000 }
        local decision = assert(svc.progress:check(HASH, { percentage = 0.7, progress = "/q", last_change = env.clock.t }))
        assert.is_true(decision.reset)
        assert.is_true(decision.newer)
        assert.are.equal("reset", decision.reason)
    end)

    it("pushes with the device identity and rounds the percentage", function()
        assert(svc.progress:push(HASH, 0.123456, "/body/x", 1700000000))
        local body = fake:last("PUT").body
        assert.are.equal(0.1235, body.percentage)
        assert.are.equal(svc:device().id, body.device_id)
        assert.are.equal("Test Boox", body.device)
        assert.are.equal(1700000000, body.timestamp)
    end)

    it("queues offline pushes, keeps only the newest per book, and replays them", function()
        fake:setOffline(true)
        assert.is_true(svc.progress:pushOrQueue(HASH, 0.3, "/a", 100).queued)
        assert.is_true(svc.progress:pushOrQueue(HASH, 0.4, "/b", 200).queued)
        svc.outbox:enqueue("progress", "progress:" .. HASH, { hash = HASH, percentage = 0.1, progress = "/old", timestamp = 50 })
        assert.are.equal(1, (svc.outbox:count()))
        assert.are.equal(0.4, svc.outbox:get("progress:" .. HASH).payload.percentage)
        fake:setOffline(false)
        local report = svc.outbox:drain()
        assert.are.equal(1, report.sent)
        assert.are.equal(0.4, remote.percentage)
        assert.are.equal(0, (svc.outbox:count()))
    end)

    it("keeps a newer queued position when an older one is pushed", function()
        fake:setOffline(true)
        svc.progress:pushOrQueue(HASH, 0.6, "/new", 200)
        fake:setOffline(false)
        assert.is_true(svc.progress:pushOrQueue(HASH, 0.3, "/old", 100).sent)
        assert.are.equal(0.6, svc.outbox:get("progress:" .. HASH).payload.percentage)
        svc.outbox:drain()
        assert.are.equal(0.6, remote.percentage)
    end)

    it("drops a queued push when the server holds a newer position from another device", function()
        fake:setOffline(true)
        svc.progress:pushOrQueue(HASH, 0.3, "/a", 100)
        fake:setOffline(false)
        remote = { percentage = 0.9, progress = "/far", device = "iPhone", device_id = "ios-1", timestamp = 150 }
        local puts = fake:count("PUT", "/api/v1/koreader/syncs/progress")
        local report = svc.outbox:drain()
        assert.are.equal(1, report.dropped)
        assert.are.equal(0.9, remote.percentage)
        assert.are.equal(puts, fake:count("PUT", "/api/v1/koreader/syncs/progress"))
        local decision = svc.sync:onBookOpen(HASH, { percentage = 0.3, progress = "/a", last_change = 100 })
        assert.are.equal(0.3, decision.progress.conflict.dropped.percentage)
        assert.is_nil(svc.progress:conflicts()[HASH])
    end)

    it("bulk-pushes in batches of 100 and reports unmatched books", function()
        fake:on("POST", "/api/v1/koreader/plugin/progress", function(req)
            local results = {}
            for _, item in ipairs(req.body.items) do table.insert(results, { hash = item.hash, accepted = item.hash ~= "bad" }) end
            return { status = 200, body = { results = results, unmatched = { "bad" } } }
        end)
        local items = {}
        for i = 1, 150 do table.insert(items, { hash = string.format("%032x", i), percentage = 0.5 }) end
        local result = assert(svc.progress:pushBulk(items))
        assert.are.equal(2, fake:count("POST", "/api/v1/koreader/plugin/progress"))
        assert.is_true(result.accepted[string.format("%032x", 150)])
        local body = fake:last("POST").body
        assert.are.equal(svc:device().id, body.deviceId)
        assert.are.equal("margin-0.1", body.pluginVersion)
        assert.truthy(body.deviceTime:match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$"))
    end)
end)
