--[[--
Secret store interface for the BookOrbit service.

Margin holds two secrets (see docs/bookorbit-api.md, section 1):
- `api_key`: the BookOrbit API key (bok_...), for the general /api/v1 routes;
- `ko_key`: md5(password) of the user's existing KOReader sync login, sent as
  `x-auth-key`. The plaintext password is never stored, only its MD5.
The KOReader username (`ko_user`) is stored here too, so a sign-out clears
everything in one place.

A backend implements get(name), set(name, value), delete(name) and
`persistent` (boolean).

Backends in M1:
- Secrets.memory(): process memory only. Used by the specs, and by the M1
  device test script, which reads its credentials from a file the tester
  creates and deletes.
- Secrets.placeholder(): the stand-in for the real store on the device. It
  keeps secrets in memory only and says so (`persistent = false`), so nothing
  is ever written in plain text. Margin therefore asks again after a restart
  until the Android Keystore-backed backend exists.

GAP (tracked in docs/margin-service.md): the Android Keystore-backed backend
needs a Java/Kotlin bridge in the launcher (alkiop/pagepotato-launcher), which
is M2+ work. Do not replace the placeholder with anything that writes secrets
to KOReader settings files, logs or the repository.
]]

local Secrets = {}

local NAMES = { api_key = true, ko_user = true, ko_key = true }
Secrets.NAMES = NAMES

local function checkName(name)
    assert(NAMES[name], "unknown secret name: " .. tostring(name))
end

local function memoryBackend(kind, persistent)
    local values = {}
    return {
        kind = kind,
        persistent = persistent,
        get = function(_, name)
            checkName(name)
            return values[name]
        end,
        set = function(_, name, value)
            checkName(name)
            assert(value == nil or type(value) == "string", "secrets are strings")
            values[name] = value
            return true
        end,
        delete = function(_, name)
            checkName(name)
            values[name] = nil
            return true
        end,
        clear = function()
            values = {}
            return true
        end,
    }
end

function Secrets.memory()
    return memoryBackend("memory", false)
end

function Secrets.placeholder()
    return memoryBackend("placeholder", false)
end

--- Clears every Margin secret from a backend (sign out).
function Secrets.clearAll(backend)
    for name in pairs(NAMES) do backend:delete(name) end
end

--- Renders a secret for logs and diagnostics: never the value itself.
function Secrets.redact(value)
    if type(value) ~= "string" or value == "" then return "(unset)" end
    return "(set, " .. #value .. " chars)"
end

return Secrets
