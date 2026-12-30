-- lune run tests/docs
-- Every Lua example in the documentation has to compile.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

local failed, count = 0, 0
for _, path in { "README.md", "docs/api.md", "docs/configuration.md", "docs/specification.md" } do
	for code in fs.readFile(path):gmatch("```lua\n(.-)```") do
		count += 1
		local ok, problem = pcall(luau.compile, code)
		if not ok then
			failed += 1
			print(`FAIL {path}: {problem}\n{code}`)
		end
	end
end
assert(count > 0 and failed == 0, `{failed} of {count} examples do not compile`)
print(`ok   {count} examples compile`)
