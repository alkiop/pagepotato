local kit = require("apps/margin/kit")
return kit.Screen:extend{ tab = "settings", build = function() return kit.text("settings", "title") end }
