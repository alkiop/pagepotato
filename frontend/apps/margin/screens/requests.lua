local kit = require("apps/margin/kit")
return kit.Screen:extend{ tab = "requests", build = function() return kit.text("requests", "title") end }
