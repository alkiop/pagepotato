-- luacheck: std +busted
describe("Margin system", function()
    local system

    before_each(function()
        package.loaded["apps/margin/system"] = nil
        package.loaded.android = nil
        system = require("apps/margin/system")
    end)

    after_each(function()
        package.loaded.android = nil
        package.loaded.rapidjson = nil
        package.loaded["apps/margin/system"] = nil
    end)

    it("lists each network once, strongest first, without hidden ones", function()
        local names, connected = {}, 0
        for _, n in ipairs(system.wifi.scanResults()) do
            table.insert(names, n.ssid .. ":" .. n.level)
            if n.connected then connected = connected + 1 end
        end
        assert.are.same({ "Home Wi-Fi:4", "Library:3", "Cafe Guest:2", "Neighbour 5G:1" }, names)
        assert.are.equal(1, connected)
    end)

    it("connects, forgets and reports failures", function()
        assert.are.same({ nil, "This network needs a password." }, { system.wifi.connect("Library", "") })
        assert.is_true(system.wifi.connect("Library", "longenough"))
        assert.are.equal("Library", system.wifi.current().ssid)
        assert.is_true(system.wifi.forget("Library"))
        assert.is_nil(system.wifi.current())
        system.wifi.setEnabled(false)
        assert.is_false(system.wifi.isEnabled())
        assert.are.same({}, system.wifi.scanResults())
        assert.is_nil((system.wifi.startScan()))
    end)

    it("knows a screen that never sleeps", function()
        assert.is_true(system.setScreenTimeout(10))
        assert.are.equal(10, system.getScreenTimeout())
        system.setScreenTimeout(35791) -- Android's largest number of milliseconds
        assert.are.equal(math.huge, system.getScreenTimeout())
    end)

    it("provides the BookOrbit secret store interface", function()
        local store = system.secretStore()
        assert.is_true(store:set("api_key", "bok_x"))
        assert.are.equal("bok_x", store:get("api_key"))
        assert.are.equal("bok_x", system.secrets.get("api_key"))
        assert.is_true(store:delete("api_key"))
        assert.is_nil(store:get("api_key"))
        assert.has_error(function() store:get("other") end)
        assert.is_false(store.persistent)
    end)

    it("talks to the Android bridge in percent-encoded strings", function()
        local sent, reply
        local env = { [0] = {
            NewStringUTF = function(_, s) sent = s; return s end,
            DeleteLocalRef = function() end,
        } }
        local jni = {
            env = env,
            to_string = function(_, s) return s end,
            callObjectMethod = function() return reply end,
        }
        jni.context = function(_, _, fn) return fn(jni) end
        package.loaded.android = { jni = jni, app = { activity = {} } }
        package.loaded.rapidjson = { decode = require("cjson").decode }
        package.loaded["apps/margin/system"] = nil
        system = require("apps/margin/system")

        reply = "%7B%22value%22%3Atrue%7D"
        assert.is_true(system.wifi.connect("Café & Co", "p=1&2🥔%"))
        assert.are.equal("wifiConnect&Caf%C3%A9%20%26%20Co&p%3D1%262%F0%9F%A5%94%25", sent)
        reply = "%7B%22error%22%3A%22No%22%7D"
        assert.are.same({ nil, "No" }, { system.wifi.forget("x") })
        reply = "%7B%7D"
        assert.are.same({}, { system.secrets.get("api_key") })
        local store = system.secretStore()
        assert.is_true(store.persistent)
        assert.are.equal("android-keystore", store.kind)
    end)
end)
