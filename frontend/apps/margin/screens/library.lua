local kit = require("apps/margin/kit")
return kit.Screen:extend{ tab = "library", build = function() return kit.text("library", "title") end }
