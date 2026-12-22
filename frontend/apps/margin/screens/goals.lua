local kit = require("apps/margin/kit")
return kit.Screen:extend{ tab = "goals", title = "Goals", build = function() return kit.v(0) end }
