--[[-- What the patches in upstream files call. docs/core-patches.md lists them. ]]

local hooks = {}

--- False in stock mode: the escape hatch turns it on until the next restart of the app.
function hooks.active()
    return not hooks.stock and G_reader_settings:nilOrTrue("margin_enabled")
end

return hooks
