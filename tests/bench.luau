--!nocheck
--[[
	How long does a dump of a large game take? Runs dump.lua on the stand-in game of tests/world.luau.

		lune run tests/bench.luau                              dump.lua, 56,637 objects, best of 3
		lune run tests/bench.luau 5000                         a smaller game (about 5,000 objects)
		lune run tests/bench.luau 56000 dump.lua old/dump.lua  two versions against each other
		lune run tests/bench.luau 56000 SaveRebuild=true       with an option

	Good for comparing two versions, not for telling how long your game will take: that depends on the game, the PC and
	the decompiler. Every run is a program of its own. "work" is measured, so close other programs, or look at the best
	of several runs. "waiting" is calculated from COST in tests/world.luau.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local serde = require("@lune/serde")

local ROUNDS = 3

local function comma(n)
	return (string.format("%d", n):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

-- one dump in this program, prints the numbers as JSON
if process.args[1] == "one" then
	local request = serde.decode("json", process.args[2])
	local W = require("./world")
	W.build(request.objects)
	local env = W.executor()
	-- loaded without starting: version 1.0 looks for writefile, later ones for GameDumperManual
	local writefile = env.writefile
	env.writefile, env.GameDumperManual = nil, true
	local dumper = luau.load(fs.readFile(request.file), { debugName = "dump", environment = env })()
	env.writefile = writefile
	local result, numbers = W.time(function()
		return dumper.Run(request.options)
	end)
	if not result or result.ok == false or result.count < request.objects then
		error("the dump failed:\n" .. table.concat(W.log, "\n"), 0)
	end
	numbers.count, numbers.errors = result.count, result.errors
	print(serde.encode("json", numbers))
	return
end

local objects, files, options = 56000, {}, {}
for _, argument in process.args do
	local name, value = argument:match("^(%a+)=(.+)$")
	if name then
		options[name] = value == "true" or (value ~= "false" and (tonumber(value) or value))
	elseif tonumber(argument) then
		objects = tonumber(argument)
	else
		table.insert(files, argument)
	end
end
if #files == 0 then
	files = { "dump.lua" }
end

local best = {}
for round = 1, ROUNDS do
	for _, file in files do
		local request = serde.encode("json", { file = file, objects = objects, options = options })
		local run = process.exec(process.env.LUNE or "lune", { "run", "tests/bench.luau", "one", request })
		if not run.ok then
			error(run.stdout .. run.stderr, 0)
		end
		local numbers = serde.decode("json", run.stdout)
		if not best[file] or numbers.total < best[file].total then
			best[file] = numbers
		end
		print(string.format("round %d  %-24s %6.2f s", round, file, numbers.total))
	end
end

print(string.format("\n%s objects, 510 scripts, best of %d:", comma(best[files[1]].count), ROUNDS))
for _, file in files do
	local n = best[file]
	print(string.format(
		"%-24s %6.2f s = %.2f s work + %.2f s waiting | %s failed reads | %d scripts decompiled | %s file calls, %.1f MB | %d MB memory | longest pause %d ms",
		file, n.total, n.work, n.waiting, comma(n.failedReads), n.decompiled, comma(n.fileCalls), n.megabytes, n.memory, n.longest * 1000
	))
end
