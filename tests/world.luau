--!nocheck
--[[
	A large stand-in game and executor for tests/bench.luau.

	The Luau work of a dump is real and measured. What a stand-in cannot have is added to a clock that only exists
	here: waiting for a frame, writing a file, decompiling a script. The numbers for that (COST) were read from real
	dumps. So a dump of half a minute needs a few seconds, and nothing has to be guessed about the Luau part.

	profile.json says which classes a game has, how often, and which kinds of values. It was counted in real dumps
	and holds no names and no texts of a game.
]]

local fs = require("@lune/fs")
local serde = require("@lune/serde")

local W = {}

local COST = {
	fileCall = 1e-3, -- one writefile or appendfile, measured live
	frame = 1 / 60,
	gameFrame = 6e-3, -- what the game itself does in a frame
	bytecode = 4e-5, -- 0.04 ms, measured live
	title = 0.2,
}

--------------------------------------------------------------------------------
-- the clock and the frames
--------------------------------------------------------------------------------

local skipped, started = 0, os.clock()
local sleeping, frameStart = {}, nil
local memory = { peak = 0, before = 0 }
local longest = 0

local function now()
	return os.clock() - started + skipped
end

local function wait(seconds)
	table.insert(sleeping, { thread = coroutine.running(), at = now() + (seconds or 0) })
	return coroutine.yield()
end

local function spawn(fn, ...)
	local thread = coroutine.create(fn)
	local ok, err = coroutine.resume(thread, ...)
	if not ok then
		error(tostring(err) .. "\n" .. debug.traceback(thread), 0)
	end
	return thread
end

-- runs fn like a script in the game, frame by frame
function W.time(fn)
	local result, done = nil, false
	skipped, started, sleeping, frameStart, longest = 0, os.clock(), {}, nil, 0
	W.reads, W.failedReads, W.fileCalls, W.bytes, W.decompiled = 0, 0, 0, 0, 0
	memory.before = gcinfo()
	memory.peak = memory.before
	spawn(function()
		result = fn()
		done = true
	end)
	while not done do
		assert(#sleeping > 0, "nobody is awake and the dump is not done")
		skipped += COST.gameFrame
		local frame = frameStart and math.max(now(), frameStart + COST.frame) or now()
		skipped += math.max(0, frame - now())
		frameStart = now()
		memory.peak = math.max(memory.peak, gcinfo())
		local due, at = sleeping, frameStart
		sleeping = {}
		for _, sleeper in due do
			if sleeper.at <= at then
				local ok, err = coroutine.resume(sleeper.thread)
				if not ok then
					error(tostring(err) .. "\n" .. debug.traceback(sleeper.thread), 0)
				end
			else
				table.insert(sleeping, sleeper)
			end
		end
		longest = math.max(longest, now() - at)
	end
	local total = now()
	return result, {
		total = total, waiting = skipped, work = total - skipped, reads = W.reads, failedReads = W.failedReads,
		decompiled = W.decompiled, fileCalls = W.fileCalls, megabytes = W.bytes / 1e6,
		memory = (memory.peak - memory.before) / 1024, longest = longest,
	}
end

--------------------------------------------------------------------------------
-- values
--------------------------------------------------------------------------------

local seed = 7
local function random(n) -- 0 .. n-1, the same game every time
	seed = (seed * 1103515245 + 12345) % 2147483648
	return math.floor(seed / 65536) % n
end

local function newType(name, methods)
	local meta = methods or {}
	meta.__type = name
	meta.__index = meta.__index or meta
	return function(value)
		return setmetatable(value, meta)
	end
end

local Vector3, Vector2, Color3 = newType("Vector3"), newType("Vector2"), newType("Color3")
local UDim, UDim2, BrickColor = newType("UDim"), newType("UDim2"), newType("BrickColor")
local CFrame = newType("CFrame", { GetComponents = function(self)
	return table.unpack(self.parts)
end })
local NumberSequence, NumberKey = newType("NumberSequence"), newType("NumberSequenceKeypoint")
local ColorSequence, ColorKey = newType("ColorSequence"), newType("ColorSequenceKeypoint")
local Enum = newType("Enum", { __tostring = function(self)
	return self.name
end })
local EnumItem = newType("EnumItem", { __tostring = function(self)
	return "Enum." .. self.EnumType.name .. "." .. self.Name
end })

local enums = {}
local function enumItem(kind)
	if not enums[kind] then
		local enum, items = Enum({ name = kind }), {}
		for i = 1, 8 do
			items[i] = EnumItem({ Name = kind .. "Item" .. i, EnumType = enum })
		end
		enums[kind] = items
	end
	return enums[kind][random(8) + 1]
end

local function single(x) -- as Roblox stores numbers in vectors and colours
	return (string.unpack("<f", string.pack("<f", x)))
end
local function real()
	return single((random(32768) - 16384) / 7.3)
end
local function unit()
	return single(random(256) / 255)
end

local MAKE = {
	bool = function()
		return random(2) == 0
	end,
	number = function()
		local kind = random(4)
		return kind == 0 and 0 or kind == 1 and 1 or kind == 2 and unit() or random(40)
	end,
	["Vector3.new"] = function()
		return Vector3({ X = real(), Y = real(), Z = random(3) == 0 and 4 or real() })
	end,
	["Vector2.new"] = function()
		return Vector2({ X = unit(), Y = 0 })
	end,
	["Color3.new"] = function()
		return Color3({ R = unit(), G = unit(), B = unit() })
	end,
	["BrickColor.new"] = function()
		return BrickColor({ Number = random(1000) })
	end,
	["UDim2.new"] = function()
		return UDim2({ X = UDim({ Scale = unit(), Offset = random(30) }), Y = UDim({ Scale = unit(), Offset = 0 }) })
	end,
	["CFrame.new"] = function()
		if random(3) == 0 then
			return CFrame({ parts = { real(), real(), real(), unit(), unit(), unit(), unit(), unit(), unit(), unit(), unit(), unit() } })
		end
		return CFrame({ parts = { real(), real(), real(), 1, 0, 0, 0, 1, 0, 0, 0, 1 } })
	end,
	["NumberSequence.new"] = function()
		return NumberSequence({ Keypoints = { NumberKey({ Time = 0, Value = unit() }), NumberKey({ Time = 1, Value = 0 }) } })
	end,
	["ColorSequence.new"] = function()
		return ColorSequence({ Keypoints = {
			ColorKey({ Time = 0, Value = Color3({ R = 1, G = 1, B = unit() }) }),
			ColorKey({ Time = 1, Value = Color3({ R = unit(), G = 0, B = 0 }) }),
		} })
	end,
}
local ASSET = { Image = true, Texture = true, TextureID = true, MeshId = true, SoundId = true, AnimationId = true }
local NAMES = {
	"Holder", "Main", "Label", "UIStroke", "UIGradient", "Wall", "Button", "Frame", "Value", "Text", "Icon", "Shadow",
	"Template", "Row", "Color", "Hazard \"A\"",
}

--------------------------------------------------------------------------------
-- objects. As in Roblox a name that does not exist is an error, and a child can be read by its name
--------------------------------------------------------------------------------

local INSTANCE, METHODS = { __type = "Instance" }, {}

INSTANCE.__index = function(self, key)
	if METHODS[key] then
		return METHODS[key]
	elseif key == "ClassName" then
		return rawget(self, "class")
	elseif key == "Parent" then
		return rawget(self, "parent")
	end
	local own = rawget(self, "own") -- functions and values of one service
	if own and own[key] ~= nil then
		return own[key]
	end
	W.reads += 1
	local value = rawget(self, "values")[key]
	if value ~= nil then
		return value
	end
	local empty, child = rawget(self, "empty"), rawget(self, "byName")[key]
	if empty and empty[key] then
		return nil
	elseif child then
		return child
	end
	W.failedReads += 1
	error(key .. " is not a valid member of " .. rawget(self, "class"), 0)
end
INSTANCE.__tostring = function(self)
	return self.values.Name
end

function METHODS.GetChildren(self)
	return table.clone(rawget(self, "children"))
end
function METHODS.GetAttributes(self)
	return rawget(self, "attributes") and table.clone(self.attributes) or {}
end
function METHODS.GetTags(self)
	return rawget(self, "tags") and table.clone(self.tags) or {}
end
function METHODS.GetFullName(self)
	return self.values.Name
end
function METHODS.FindFirstChild(self, name)
	return rawget(self, "byName")[name]
end
function METHODS.FindFirstChildOfClass(self, class)
	for _, child in self.children do
		if child.class == class then
			return child
		end
	end
	return nil
end

local function newObject(class, name, parent, values)
	local self = setmetatable({ class = class, parent = parent or false, children = {}, byName = {}, values = values or {} }, INSTANCE)
	self.values.Name = name
	if self.values.Archivable == nil then
		self.values.Archivable = true
	end
	if parent then
		table.insert(rawget(parent, "children"), self)
		if not rawget(parent, "byName")[name] then
			rawget(parent, "byName")[name] = self
		end
	end
	return self
end

--------------------------------------------------------------------------------
-- the game
--------------------------------------------------------------------------------

local LINE = "    local v%d = u%d:FindFirstChild(\"Thing%d\") -- upvalues: u%d (copy)\n"

-- 510 scripts as in a real dump: most are short, every tenth is long, a third are copies of others
local function addScripts(roots)
	local sources = {}
	for k = 1, 500 do
		local script
		if k % 3 == 0 and #sources > 10 then
			script = sources[random(#sources) + 1]
		else
			local size = random(10) == 0 and 100000 + random(300000) or 2000 + random(30000)
			local lines = {}
			for i = 1, 40 do
				lines[i] = string.format(LINE, i, k, k * i, k)
			end
			local block = table.concat(lines)
			script = {
				source = "-- script " .. k .. "\n" .. string.rep(block, math.ceil(size / #block)),
				bytecode = "\3bytecode" .. k .. string.rep("\0", 200),
			}
			table.insert(sources, script)
		end
		local parent = roots[2 + k % 2]
		if k % 9 == 0 then
			parent = newObject("Folder", "Pack" .. k, parent)
		end
		local class = k % 5 == 0 and "LocalScript" or "ModuleScript"
		rawset(newObject(class, "Module" .. k, parent, { Enabled = k % 5 == 0 and true or nil }), "script", script)
	end
	for _ = 1, 10 do
		newObject("Script", "Health", roots[1]) -- scripts of the server have no code on the client
	end
end

function W.build(count)
	local classes, shares = {}, 0
	for _, class in serde.decode("json", fs.readFile("tests/profile.json")).classes do
		if not class.class:find("Script$") then
			shares += class.share
			table.insert(classes, { upTo = shares, class = class })
		end
	end
	local game, services = newObject("DataModel", "Ugc"), {}
	local function service(name)
		services[name] = services[name] or newObject(name, name, game)
		return services[name]
	end
	local roots = { service("Workspace"), service("ReplicatedStorage"), service("StarterGui"), service("Lighting"), service("SoundService") }
	service("CoreGui")
	service("CorePackages")
	service("Chat")
	local me = newObject("Player", "Tester", service("Players"), { UserId = 1, DisplayName = "Tester" })
	rawset(me, "empty", { Character = true, Team = true })
	newObject("PlayerGui", "PlayerGui", me)

	local made = 0
	local function newOne(parent, class)
		local values = {}
		for name, kind in class.props do
			if ASSET[name] then
				values[name] = random(3) == 0 and "" or "rbxassetid://" .. (1000000 + random(5000) * 37)
			elseif kind == "string" then
				values[name] = name == "Text" and "Line " .. random(900) .. (random(5) == 0 and "\nsecond <b>\"x\"</b>" or "") or "abc" .. random(90)
			elseif kind:sub(1, 5) == "Enum." then
				values[name] = enumItem(kind:sub(6))
			elseif MAKE[kind] then
				values[name] = MAKE[kind]()
			end
		end
		local object = newObject(class.class, random(4) == 0 and NAMES[random(#NAMES) + 1] or class.class, parent, values)
		if random(25) == 0 then
			object.attributes = { Kind = "demo", Level = random(9) }
		end
		if random(60) == 0 then
			object.tags = { "Important" }
		end
		made += 1
		return object
	end
	-- objects go into earlier ones, on average about as deep as in the real dumps
	local spots = { { roots[1], 1 }, { roots[2], 1 }, { roots[3], 1 } }
	while made < count do
		local spot = spots[#spots - random(math.min(#spots, 60))]
		if random(400) == 0 then
			spot = { roots[random(3) + 1], 1 }
		end
		for _ = 1, 1 + random(7) do
			local pick, class = random(1e4) / 1e4 * shares, classes[1].class
			for _, entry in classes do
				if pick <= entry.upTo then
					class = entry.class
					break
				end
			end
			local object = newOne(spot[1], class)
			if spot[2] < 11 and random(3) == 0 then
				table.insert(spots, { object, spot[2] + 1 })
			end
		end
	end
	for _, name in { "BuyUpgrade", "Sync", "Equip" } do
		newObject("RemoteEvent", name, roots[2])
	end
	for k = 1, 60 do
		newObject("ProximityPrompt", "Prompt" .. k, roots[1])
	end
	addScripts(roots)
	W.game, W.me = game, me
	-- services that are only asked for are not in the list of objects, so every version counts the same
	W.service = function(name)
		services[name] = services[name] or newObject(name, name)
		return services[name]
	end
end

--------------------------------------------------------------------------------
-- the executor. A new one for every dump
--------------------------------------------------------------------------------

function W.executor()
	local files, env = {}, {}
	local game = W.game
	rawset(game, "own", {
		PlaceId = 1, GameId = 1, PlaceVersion = 1, JobId = "job", CreatorId = 2, CreatorType = "Group",
		GetService = function(_, name)
			return W.service(name)
		end,
		IsLoaded = function()
			return true
		end,
	})
	rawset(W.service("RunService"), "own", { IsStudio = function()
		return false
	end })
	rawset(W.service("MarketplaceService"), "own", { GetProductInfoAsync = function()
		wait(COST.title)
		return { Name = "Bench World" }
	end })
	rawset(W.service("HttpService"), "own", { JSONEncode = function(_, value)
		return serde.encode("json", value)
	end })
	rawset(W.service("Players"), "own", { LocalPlayer = W.me, GetPlayers = function()
		return { W.me }
	end })
	rawset(W.service("StarterGui"), "own", { SetCore = function() end })
	env.game, env.workspace = game, W.service("Workspace")

	local function write(path, data)
		W.fileCalls += 1
		W.bytes += #data
		skipped += COST.fileCall
		files[path] = files[path] or {}
		table.insert(files[path], data)
	end
	env.writefile = function(path, data)
		files[path] = nil
		write(path, data)
	end
	env.appendfile = function(path, data)
		assert(type(files[path]) == "table", "the file does not exist")
		write(path, data)
	end
	env.makefolder = function(path)
		files[path] = true
	end
	env.isfolder = function(path)
		return files[path] == true
	end

	-- measured in Potassium: every script is there in the next frame, of 47 bytes or 64 kB, also when 32 are handed over at once
	env.decompile = function(object)
		W.decompiled += 1
		local script = rawget(object, "script")
		if not script then
			skipped += 1e-3
			return "-- Empty bytecode"
		end
		wait(0)
		return script.source
	end
	env.getscriptbytecode = function(object)
		skipped += COST.bytecode
		local script = rawget(object, "script")
		return script and script.bytecode or error("no bytecode", 0)
	end
	env.getproperties = function() -- it exists, but the list is empty, as in the live dumps
		return { Name = 1 }
	end
	env.getconnections = function()
		return {}
	end

	env.typeof = function(value)
		local kind = typeof(value)
		local meta = kind == "table" and getmetatable(value)
		return meta and meta.__type or kind
	end
	env.task = { wait = wait, spawn = spawn, defer = spawn }
	env.os = setmetatable({ clock = now }, { __index = os })
	env.Enum = { Axis = { GetEnumItems = function()
		return {}
	end }, NormalId = { GetEnumItems = function()
		return {}
	end } }
	env.Instance = { new = function(class)
		return newObject(class, class)
	end }
	W.log = {}
	env.print = function(...)
		table.insert(W.log, table.concat({ ... }, " "))
	end
	env.getgenv = function()
		return env
	end
	env._G = env
	return env
end

return W
