local app = require("apps/margin/app")
local kit = require("apps/margin/kit")

local Account = kit.Screen:extend{ title = "Account", live = true }

local function signOut()
    local queued = app.service.outbox:count()
    local message = "Sign out of BookOrbit? Downloaded books stay on this device."
    if queued > 0 then
        message = message .. " " .. (queued == 1 and "1 change hasn't" or queued .. " changes haven't")
            .. " been synced yet and will be sent when you sign in again."
    end
    kit.ask(message, { { "Cancel" }, { "Sign out", function()
        app.service:signOut()
        app:go("setup")
    end } })
end

function Account:build(width)
    local account = app.service.store:ns("account")
    local has_key = app.service.config:hasKey()
    return kit.col{
        kit.item(width, "Signed in as", account.name or account.user or ""),
        kit.item(width, "BookOrbit", (account.server or ""):gsub("^%a+://", ""):gsub("/api/v1$", "")),
        kit.item(width, "Requests", has_key and "On" or "Off"),
        kit.item(width, "Sign in again", kit.icon("forward"), function()
            app:push(require("apps/margin/screens/signin"):new{})
        end),
        kit.item(width, "Sign out", kit.icon("forward"), signOut),
        kit.note(width, has_key and "Sign in again if BookOrbit stops accepting this device, or to change who reads on it."
            or "The sign-in file covers reading and syncing. To request books too, sign in again with your password."),
    }
end

return Account
