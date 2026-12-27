--!nocheck
--[[
	Runs dump.lua against a small stand-in for Roblox and an executor, and checks the files it writes.

		lune run tests/harness.lua                 tests dump.lua
		lune run tests/harness.lua other/dump.lua  tests another version

	Run it from the folder of the repo. The test of tools/to_place.luau starts lune once more; set LUNE when it is not
	in your PATH.

	Time is a counter here, not the clock of the PC: a pause moves it by one frame, a read by a few
	microseconds. So "a script hangs for 20 seconds" takes no time, and every run gives the same result.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")

local DUMPER = process.args[1] or "dump.lua"
local SOURCE = fs.readFile(DUMPER)

local passed, failures = 0, {}
local currentCase = ""

local function check(name, cond, detail)
	if cond then
		passed += 1
		print("PASS  " .. name)
	else
		table.insert(failures, currentCase .. ": " .. name)
		print("FAIL  " .. name .. "  " .. tostring(detail or ""):sub(1, 400))
	end
end

--------------------------------------------------------------------------------
-- instances. As strict as Roblox: a name that does not exist throws
--------------------------------------------------------------------------------

-- a property that exists and is empty, like the PrimaryPart of a new Model
local NIL = {}

-- what a new object of the class looks like. Classes that are missing here have no properties of their own
local DEFAULTS = {
	Part = { Anchored = false, Size = roblox.Vector3.new(4, 1, 2), Position = roblox.Vector3.zero, Transparency = 0, RootPriority = 0 },
	Model = { PrimaryPart = NIL },
	ObjectValue = { Value = NIL },
	StringValue = { Value = "" },
	NumberValue = { Value = 0 },
	Frame = { Visible = true, ZIndex = 1, Rotation = 0, BackgroundColor3 = roblox.Color3.fromRGB(163, 162, 165) },
	TextLabel = { Text = "Label", Visible = true, ZIndex = 1 },
	Sound = { SoundId = "", Volume = 0.5 },
	Decal = { Texture = "" },
	ProximityPrompt = { ActionText = "Interact", ObjectText = "", HoldDuration = 0, MaxActivationDistance = 10, Enabled = true },
	NewestThing = { Glow = 1 }, -- a class Roblox adds after the list in dump.lua was made
}
-- Instance.new refuses these
local ENGINE_MADE = { Player = true, PlayerGui = true, PlayerScripts = true, Terrain = true, DataModel = true }
local EVENTS = {
	RemoteEvent = "OnClientEvent", UnreliableRemoteEvent = "OnClientEvent", BindableEvent = "Event",
	ProximityPrompt = "Triggered", ClickDetector = "MouseClick",
}

local INSTANCE, SIGNAL = {}, {}
local METHODS = {}
local reads = { good = 0, failed = 0 }
local spend -- moves the time on, set by newWorld

local function newInstance(class, name, parent, props)
	local self = setmetatable({ class = class, props = { Name = name or class, Archivable = true }, children = {}, attributes = {}, tags = {} }, INSTANCE)
	for key, value in DEFAULTS[class] or {} do
		self.props[key] = value
	end
	for key, value in props or {} do
		self.props[key] = value
	end
	if parent then
		self.Parent = parent
	end
	return self
end

local function fullName(inst)
	local parent = rawget(inst, "parent")
	local name = rawget(inst, "props").Name
	return parent and rawget(parent, "class") ~= "DataModel" and fullName(parent) .. "." .. name or name
end

INSTANCE.__index = function(self, key)
	if key == "ClassName" then
		return rawget(self, "class")
	elseif key == "Parent" then
		return rawget(self, "parent")
	elseif METHODS[key] then
		return METHODS[key]
	end
	local own = rawget(self, "own") -- functions and values of one service
	if own and own[key] ~= nil then
		return own[key]
	end
	spend(1e-6)
	reads.good += 1
	if rawget(self, "locked") and rawget(self, "locked")[key] then
		error("The current thread cannot read '" .. key .. "' (lacking capability RobloxScript)", 0)
	end
	local value = rawget(self, "props")[key]
	if value == NIL then
		return nil
	elseif value ~= nil then
		return value
	end
	if key == EVENTS[rawget(self, "class")] then
		if not rawget(self, "signal") then
			rawset(self, "signal", setmetatable({ connections = {} }, SIGNAL))
		end
		return rawget(self, "signal")
	end
	for _, child in rawget(self, "children") do
		if rawget(child, "props").Name == key then
			return child
		end
	end
	reads.good -= 1
	reads.failed += 1
	spend(8e-6)
	error(tostring(key) .. " is not a valid member of " .. rawget(self, "class") .. " \"" .. fullName(self) .. "\"", 0)
end

INSTANCE.__newindex = function(self, key, value)
	if key ~= "Parent" then
		if rawget(self, "strictSet") and rawget(self, "props")[key] == nil then
			error(key .. " is not a valid member of " .. rawget(self, "class"), 0)
		end
		rawget(self, "props")[key] = value
		return
	end
	local old = rawget(self, "parent")
	if old then
		table.remove(rawget(old, "children"), table.find(rawget(old, "children"), self))
	end
	rawset(self, "parent", value)
	if value then
		table.insert(rawget(value, "children"), self)
	end
end
INSTANCE.__tostring = function(self)
	return rawget(self, "props").Name
end

function METHODS.GetChildren(self)
	return table.clone(rawget(self, "children"))
end
function METHODS.GetDescendants(self)
	local out = {}
	for _, child in rawget(self, "children") do
		table.insert(out, child)
		for _, deeper in METHODS.GetDescendants(child) do
			table.insert(out, deeper)
		end
	end
	return out
end
function METHODS.FindFirstChild(self, name, deep)
	for _, child in deep and METHODS.GetDescendants(self) or rawget(self, "children") do
		if rawget(child, "props").Name == name then
			return child
		end
	end
	return nil
end
function METHODS.FindFirstChildOfClass(self, class)
	for _, child in rawget(self, "children") do
		if rawget(child, "class") == class then
			return child
		end
	end
	return nil
end
function METHODS.IsA(self, class)
	return rawget(self, "class") == class
end
function METHODS.GetAttributes(self)
	spend(rawget(self, "slow") or 1e-6)
	if rawget(self, "attributes") == NIL then
		error("the attributes cannot be read", 0)
	end
	return table.clone(rawget(self, "attributes"))
end
function METHODS.SetAttribute(self, name, value)
	rawget(self, "attributes")[name] = value
end
function METHODS.GetTags(self)
	return table.clone(rawget(self, "tags"))
end
function METHODS.AddTag(self, name)
	table.insert(rawget(self, "tags"), name)
end
function METHODS.GetFullName(self)
	return fullName(self)
end
function METHODS.Destroy(self)
	self.Parent = nil
end

SIGNAL.__index = {
	Connect = function(self, fn)
		table.insert(rawget(self, "connections"), { Function = fn })
	end,
}

local function typeofHere(value)
	local mt = type(value) == "table" and getmetatable(value)
	return mt == INSTANCE and "Instance" or mt == SIGNAL and "RBXScriptSignal" or typeof(value)
end

local function build(parent, spec)
	for _, def in spec do
		build(newInstance(def[1], def[2], parent, def[3]), def[4] or {})
	end
end

-- like HttpService: text that is not UTF-8 and endless numbers make the whole call fail
local function jsonEncode(value)
	local kind = type(value)
	if kind == "string" then
		if not utf8.len(value) then
			error("Can't convert to JSON", 0)
		end
		return serde.encode("json", value)
	elseif kind == "number" then
		if value ~= value or math.abs(value) == math.huge then
			error("Can't convert to JSON", 0)
		end
		return tostring(value)
	elseif kind == "boolean" then
		return tostring(value)
	elseif kind ~= "table" then
		return "null"
	end
	local parts = {}
	if #value > 0 or next(value) == nil then
		for _, item in value do
			table.insert(parts, jsonEncode(item))
		end
		return "[" .. table.concat(parts, ",") .. "]"
	end
	for key, item in value do
		table.insert(parts, jsonEncode(tostring(key)) .. ":" .. jsonEncode(item))
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

--------------------------------------------------------------------------------
-- a game, an executor and a clock
--------------------------------------------------------------------------------

local TYPES = {}
for _, name in {
	"Vector3", "Vector2", "CFrame", "Color3", "UDim", "UDim2", "BrickColor", "NumberSequence", "NumberSequenceKeypoint",
	"ColorSequence", "ColorSequenceKeypoint", "NumberRange", "Font", "Enum", "Rect", "PhysicalProperties", "Axes", "Faces", "Ray",
} do
	TYPES[name] = roblox[name]
end

local function newGame(title)
	local game = newInstance("DataModel", "Ugc")
	local services = {}
	local function service(name)
		services[name] = services[name] or newInstance(name, name, game)
		return services[name]
	end
	rawset(game, "own", {
		PlaceId = 123456,
		GameId = 777,
		PlaceVersion = 42,
		JobId = "job-abc",
		CreatorId = 98765,
		CreatorType = "Group",
		GetService = function(_, name)
			return service(name)
		end,
		IsLoaded = function()
			return true
		end,
	})
	rawset(service("Workspace"), "own", { StreamingEnabled = true })
	rawset(service("RunService"), "own", { IsStudio = function() return false end })
	rawset(service("HttpService"), "own", { JSONEncode = function(_, value) return jsonEncode(value) end })
	rawset(service("MarketplaceService"), "own", { GetProductInfoAsync = function(_, placeId)
		assert(placeId == 123456, "product info asked for the wrong place")
		return { Name = title }
	end })
	local players = service("Players")
	local me = newInstance("Player", "Tester", players, { UserId = 1, DisplayName = "Tester", Character = NIL })
	rawset(players, "own", { LocalPlayer = me, GetPlayers = function() return { me } end })
	return game, service, me
end

--[[
	newWorld(setup) -> W
		setup.title     name of the game on the website
		setup.without   list of executor functions that are missing
	W.game, W.service(name), W.me      build the game with these before the dump
	W.env                              the executor's globals, change them before the dump
	W.dump(options) -> result or nil   nil when it never came to an end
	W.paste()                          pastes the whole file and runs it, like a person does
	W.start(fn), W.untilDone()         several things at the same time
	W.log, W.logAt, W.notes            lines in the console, when they came, messages on the screen
	W.file(name)                       text of a file of the newest dump, "" when it is missing
]]
local function newWorld(setup)
	setup = setup or {}
	local W = { files = {}, order = {}, log = {}, logAt = {}, notes = {}, decompiled = {}, atOnce = 0, mostAtOnce = 0, longestHold = 0, frames = 0, scriptSource = {} }
	local now, sleeping, holdStart = 0, {}, 0
	reads.good, reads.failed = 0, 0
	function spend(seconds)
		now += seconds
	end
	W.now = function()
		return now
	end
	W.spend = function(seconds)
		now += seconds
	end

	W.game, W.service, W.me = newGame(setup.title or "Harness: Game \u{1F4B0}")
	W.service("ReplicatedStorage")
	rawset(W.service("StarterGui"), "own", { SetCore = function(_, what, note)
		assert(what == "SendNotification" and type(note.Title) == "string" and type(note.Text) == "string" and type(note.Duration) == "number")
		table.insert(W.notes, note.Text)
	end })

	local env = { task = {}, game = W.game, workspace = W.service("Workspace"), typeof = typeofHere }
	W.env = env
	for _, name in {
		"assert", "error", "getmetatable", "ipairs", "next", "pairs", "pcall", "rawequal", "rawget", "rawset", "rawlen", "select",
		"setmetatable", "tonumber", "type", "unpack", "xpcall", "math", "string", "table", "coroutine", "utf8", "bit32", "buffer", "debug",
	} do
		env[name] = getfenv()[name]
	end
	for name, value in TYPES do
		env[name] = value
	end
	env._G = env
	env.getgenv = function()
		return env
	end
	env.tostring = function(value)
		-- Roblox says "Material" for Enum.Material, lune says "Enum.Material"
		return typeof(value) == "Enum" and tostring(value):gsub("^Enum%.", "") or tostring(value)
	end
	env.print = function(...)
		local parts = {}
		for i = 1, select("#", ...) do
			parts[i] = tostring((select(i, ...)))
		end
		-- every message of the dumper begins with the time. The rest of the tests is about the text behind it
		local line = table.concat(parts, " ")
		local text, stamped = line:gsub("^%[dump%] %d%d:%d%d:%d%d  ", "[dump] ")
		if line:find("^%[dump%]") and stamped == 0 then
			W.withoutTime = line
		end
		table.insert(W.log, text)
		table.insert(W.logAt, now)
	end
	env.Instance = { new = function(class)
		if ENGINE_MADE[class] or class:find("Service$") or class == "Workspace" then
			error("Unable to create an Instance of type \"" .. class .. "\"", 0)
		end
		return newInstance(class)
	end }
	env.os = { clock = function()
		now += 1e-7
		return now
	end, date = os.date, time = os.time }
	env.loadstring = function(source)
		local ok, bytecode = pcall(luau.compile, source)
		if not ok then
			return nil, tostring(bytecode)
		end
		return luau.load(bytecode, { environment = env })
	end

	-- threads: everybody who waits comes back in the next frame
	function env.task.wait(seconds)
		table.insert(sleeping, { thread = coroutine.running(), at = now + (seconds or 0) })
		return coroutine.yield()
	end
	function env.task.spawn(fn, ...)
		local thread = coroutine.create(fn)
		local ok, err = coroutine.resume(thread, ...)
		if not ok then
			error("thread died: " .. tostring(err))
		end
		return thread
	end
	local function runUntil(done)
		while not done() and now < 5000 do
			W.longestHold = math.max(W.longestHold, now - holdStart)
			if #sleeping == 0 then
				return false -- everybody is gone and it is not done
			end
			now += 1 / 60
			W.frames += 1
			holdStart = now
			if W.onFrame then
				W.onFrame()
			end
			local due = sleeping
			sleeping = {}
			for _, sleeper in due do
				if sleeper.at > now then
					table.insert(sleeping, sleeper)
				elseif not (W.killed and W.killed()) then
					local ok, err = coroutine.resume(sleeper.thread)
					if not ok then
						print("      thread died: " .. tostring(err))
					end
				end
			end
		end
		return done()
	end

	-- files, as Potassium has them
	local function put(path, data, mode)
		assert(type(path) == "string" and type(data) == "string", "bad arguments")
		-- Potassium mangles other bytes in paths, and writing into such a folder crashed the game
		assert(not path:find("[\128-\255]"), "non-ASCII path: " .. path)
		local folder = path:match("^(.*)/")
		assert(folder == nil or W.files[folder] == true, "the folder does not exist: " .. path)
		if W.disk then
			W.disk(path, data)
		end
		now += 1e-3
		table.insert(W.order, path)
		if mode == "append" then
			assert(type(W.files[path]) == "string", "the file does not exist: " .. path)
			W.files[path] ..= data
		else
			W.files[path] = data
		end
	end
	env.writefile = function(path, data)
		put(path, data, "write")
	end
	env.appendfile = function(path, data)
		put(path, data, "append")
	end
	env.makefolder = function(path)
		assert(not path:find("[\128-\255]"), "non-ASCII path: " .. path)
		W.files[path] = W.files[path] or true
	end
	env.isfolder = function(path)
		return W.files[path] == true
	end

	-- the decompiler waits for a frame like the one in Potassium
	env.decompile = function(inst)
		table.insert(W.decompiled, inst.Name)
		W.atOnce += 1
		W.mostAtOnce = math.max(W.mostAtOnce, W.atOnce)
		env.task.wait()
		W.atOnce -= 1
		return W.scriptSource[inst.Name] or "-- decompiled " .. inst:GetFullName()
	end
	env.getscriptbytecode = function(inst)
		return "\3code of " .. inst:GetFullName()
	end
	-- strict like an executor: only a signal is accepted, never the object
	env.getconnections = function(signal)
		assert(typeofHere(signal) == "RBXScriptSignal", "getconnections: RBXScriptSignal expected")
		return table.clone(rawget(signal, "connections"))
	end
	-- the function exists in Potassium, but ipairs over its answer finds nothing
	env.getproperties = function(inst)
		return table.clone(rawget(inst, "props"))
	end
	for _, name in setup.without or {} do
		env[name] = nil
	end

	local function chunk()
		return luau.load(W.source or SOURCE, { debugName = "dump", environment = env, injectGlobals = false })
	end
	function W.load()
		-- GameDumperManual keeps the file from starting by itself. Version 1.0 did not know it, it looks for writefile
		local writefile = env.writefile
		env.writefile, env.GameDumperManual = nil, true
		local dumper = chunk()()
		env.writefile, env.GameDumperManual = writefile, nil
		return dumper
	end

	local jobs = {}
	-- runs fn beside everything else, returns { done, result }
	function W.start(fn, ...)
		local job = { done = false, result = nil }
		table.insert(jobs, job)
		if #jobs == 1 then
			holdStart = now
		end
		local given = table.pack(...)
		coroutine.resume(coroutine.create(function()
			local ok, answer = pcall(fn, table.unpack(given, 1, given.n))
			job.done, job.result = true, ok and answer or nil
			if not ok then
				print("      it failed: " .. tostring(answer))
			end
		end))
		return job
	end
	-- lets the time run until everything that was started is done, or until check() says stop. false when it never is
	function W.untilDone(check)
		local finished = runUntil(function()
			if check and check() then
				return true
			end
			for _, job in jobs do
				if not job.done then
					return false
				end
			end
			return true
		end)
		if not check then
			jobs = {}
			W.finished = finished
		end
		return finished
	end
	function W.dump(options)
		W.dumper = W.dumper or W.load()
		local job = W.start(W.dumper.Run, options)
		return W.untilDone() and job.result or nil
	end
	function W.paste()
		local job = W.start(chunk())
		return W.untilDone() and job.result or nil
	end

	function W.root()
		local newest
		for path in W.files do
			local root = path:match("^(game dumps/[^/]+)$")
			if root and (not newest or root > newest) then
				newest = root
			end
		end
		return (newest or "nowhere") .. "/"
	end
	function W.file(name)
		local data = W.files[W.root() .. name]
		return type(data) == "string" and data or ""
	end
	-- folders of all dumps
	function W.dumps()
		local roots = {}
		for path in W.files do
			if path:match("^game dumps/[^/]+$") then
				table.insert(roots, path)
			end
		end
		table.sort(roots)
		return roots
	end
	-- everything in the console, one line per message
	function W.console()
		return table.concat(W.log, "\n") .. "\n"
	end
	function W.has(name)
		return type(W.files[W.root() .. name]) == "string"
	end
	-- names of the files in a folder of the dump
	function W.list(folder)
		local names, root = {}, W.root() .. folder .. "/"
		for path, data in W.files do
			if type(data) == "string" and path:sub(1, #root) == root then
				table.insert(names, path:sub(#root + 1))
			end
		end
		table.sort(names)
		return names
	end
	-- records of data/nodes.ndjson in their order; a line that is no JSON counts in the second value
	function W.records()
		local records, broken = {}, 0
		for line in W.file("data/nodes.ndjson"):gmatch("[^\n]+") do
			local ok, record = pcall(serde.decode, "json", line)
			if ok and record.Id then
				table.insert(records, record)
			else
				broken += 1
			end
		end
		return records, broken
	end
	function W.record(name)
		for _, record in W.records() do
			if record.Name == name then
				return record
			end
		end
		return { Props = {}, Attributes = {}, Path = {} }
	end
	return W
end

local cases = {}
local function case(name, fn)
	table.insert(cases, { name = name, fn = fn })
end

local function has(text, part)
	return text:find(part, 1, true) ~= nil
end

-- reads a Luau expression back
local function value(text)
	local ok, result = pcall(function()
		local env = table.clone(TYPES)
		env.math = math
		return luau.load(luau.compile("return " .. text), { environment = env })()
	end)
	return ok and result or nil
end

--------------------------------------------------------------------------------
-- a small game with a bit of everything
--------------------------------------------------------------------------------

local function smallGame()
	local W = newWorld()
	local workspace, storage = W.service("Workspace"), W.service("ReplicatedStorage")
	build(workspace, {
		{ "Folder", "Gameplay", {}, {
			{ "Part", "Baseplate", { Size = roblox.Vector3.new(10, 1, 10), Position = roblox.Vector3.new(0, 5, 0) } },
			{ "Folder", "Doors", {}, { { "Model", "Door1", {}, { { "Part", "Hinge", { Anchored = true } } } } } },
			{ "StringValue", "Greeting", { Value = "hello world" } },
			{ "NumberValue", "Score", { Value = 42 } },
		} },
		{ "LocalScript", "MainClient" },
		{ "LocalScript", "Coin\u{1F4B0}Shop" },
		{ "Sound", "Music", { SoundId = "rbxassetid://1234567", Volume = 0.25 } },
		{ "Decal", "Logo", { Texture = "rbxassetid://7654321" } },
	})
	-- Roblox's own library: every module there came back empty after 0.4 s each (measured live)
	build(W.service("CorePackages"), { { "ModuleScript", "RoactLib" } })
	build(storage, {
		{ "RemoteEvent", "FireGun" }, { "RemoteEvent", "Unheard" }, { "UnreliableRemoteEvent", "Aim" }, { "BindableEvent", "Opened" },
		{ "ProximityPrompt", "Talk" }, { "ClickDetector", "Button" }, { "RemoteFunction", "GetStats" }, { "ModuleScript", "Config" },
	})
	for name, times in { FireGun = 2, Aim = 1, Opened = 3, Talk = 1, Button = 2 } do
		local remote = storage:FindFirstChild(name)
		for _ = 1, times do
			remote[EVENTS[remote.ClassName]]:Connect(function() end)
		end
	end
	local gameplay = workspace:FindFirstChild("Gameplay")
	newInstance("ObjectValue", "Target", gameplay, { Value = gameplay:FindFirstChild("Baseplate") })
	local host = newInstance("Folder", "WithAttrs", gameplay)
	host:SetAttribute("Kind", "demo")
	host:AddTag("Important")
	return W
end

-- runs a rebuild.lua in an empty place, returns the place or nil and the error
local function rebuildIn(source)
	local place = newInstance("DataModel", "Place")
	local services = {}
	rawset(place, "own", { GetService = function(_, name)
		if not services[name] then
			if name == "?" then
				error("'?' is not a valid Service name", 0)
			end
			services[name] = newInstance(name, name, place)
		end
		return services[name]
	end })
	local env = table.clone(TYPES)
	for _, name in { "pcall", "error", "print", "ipairs", "pairs", "math", "string", "table", "tostring", "select" } do
		env[name] = getfenv()[name]
	end
	env.print = function() end
	env.game, env.workspace = place, place:GetService("Workspace")
	env.Instance = { new = function(class)
		if ENGINE_MADE[class] then
			error("Unable to create an Instance of type " .. class, 0)
		end
		return newInstance(class)
	end }
	local okCompile, bytecode = pcall(luau.compile, source)
	if not okCompile then
		return nil, "does not compile: " .. tostring(bytecode)
	end
	local ok, err = pcall(luau.load(bytecode, { environment = env }))
	return ok and place or nil, err
end

case("a small game", function()
	local W = smallGame()
	-- a tiny flush size makes the big files take many appends
	local result = W.dump({ FlushBytes = 300, SaveRebuild = true, SnapshotPlayers = true }) or {}
	check("objects dumped", (result.count or 0) >= 20, result.count)
	check("no errors", result.errors == 0, W.file("summary.txt"))
	check("own folder named after the game and time",
		W.root():match("^game dumps/Harness_ Game_%d%d%d%d%-%d%d%-%d%d_%d%d%-%d%d%-%d%d/$") ~= nil, W.root())
	for _, name in { "summary.txt", "tree.txt", "assets.txt", "remotes.txt", "players.txt", "rebuild/rebuild.lua" } do
		check(name .. " written", W.has(name))
	end
	local scripts = table.concat(W.list("scripts"), " ")
	check("a script with an emoji in its name gets a plain file name", has(scripts, "_CoinShop.lua"), scripts)
	check("scripts are saved", W.file("scripts/" .. (W.list("scripts")[1] or "")):find("^%-%- decompiled") ~= nil)
	check("CorePackages is never decompiled", #W.decompiled > 0 and not table.find(W.decompiled, "RoactLib"))
	check("interesting list", has(W.file("interesting/RemoteEvent.txt"), "ReplicatedStorage.FireGun\tRemoteEvent\n"))
	check("asset ids", has(W.file("assets.txt"), "1234567\tSound\tSoundId\tWorkspace.Music"), W.file("assets.txt"))

	-- remotes.txt: class, connections, path; one "    <- source" line per listener
	local remotes = W.file("remotes.txt") .. "\n"
	check("remotes header", remotes:match("^[^\n]*") == "# class\tconnections\tpath")
	for _, row in {
		"RemoteEvent\t2\tReplicatedStorage.FireGun", "RemoteEvent\t0\tReplicatedStorage.Unheard",
		"UnreliableRemoteEvent\t1\tReplicatedStorage.Aim", "BindableEvent\t3\tReplicatedStorage.Opened",
		"ProximityPrompt\t1\tReplicatedStorage.Talk", "ClickDetector\t2\tReplicatedStorage.Button",
		"RemoteFunction\t-\tReplicatedStorage.GetStats",
	} do
		check("remotes row " .. row:gsub("\t", " "), has(remotes, "\n" .. row .. "\n"), remotes)
	end
	check("one line per listener", select(2, remotes:gsub("\n    <%- [^\n]+", "")) == 9)

	local records, broken = W.records()
	check("one record per object", #records == result.count and broken == 0, #records .. " of " .. tostring(result.count))
	local props = W.file("data/props.txt")
	check("readable properties", has(props, " Workspace.Gameplay.Doors.Door1.Hinge (Part)\n") and has(props, "Anchored = true\n"))
	check("readable attributes and tags", has(props, "Attribute Kind = \"demo\"\n") and has(props, "Tag Important\n"))
	check("only the two big files in data/", table.concat(W.list("data"), " ") == "nodes.ndjson props.txt")

	-- rebuild
	local place, err = rebuildIn(W.file("rebuild/rebuild.lua"))
	check("rebuild runs", place ~= nil, err)
	if place then
		local function find(name)
			return place:FindFirstChild(name, true) or { class = "missing", props = {}, attributes = {}, tags = {} }
		end
		check("rebuild: nested part with its property", place.Workspace.Gameplay.Doors.Door1.Hinge.Anchored == true)
		check("rebuild: remotes", find("FireGun").class == "RemoteEvent" and find("GetStats").class == "RemoteFunction")
		check("rebuild: sound", find("Music").props.SoundId == "rbxassetid://1234567")
		check("rebuild: values", find("Greeting").props.Value == "hello world" and find("Score").props.Value == 42)
		check("rebuild: reference", find("Target").props.Value == find("Baseplate"))
		check("rebuild: attribute and tag", find("WithAttrs").attributes.Kind == "demo" and find("WithAttrs").tags[1] == "Important")
	end

	local first = W.root()
	local second = W.dump({ FlushBytes = 1048576 }) or {}
	check("the next dump gets its own folder", second.output ~= nil and second.output ~= first and type(W.files[second.output .. "summary.txt"]) == "string")
end)

--------------------------------------------------------------------------------
-- the first use: what somebody sees who has never read the guide
--------------------------------------------------------------------------------

local function threeScripts()
	local W = newWorld({ title = "Lantern Harbor" })
	for i = 1, 3 do
		newInstance("ModuleScript", "Module" .. i, W.service("ReplicatedStorage"))
	end
	return W
end

case("paste and run", function()
	local W = smallGame()
	local dumper = W.paste()
	local count = #W.records()
	check("it starts by itself, once", W.finished == true and dumper ~= nil and #W.dumps() == 1 and count > 20, #W.dumps() .. " folders")
	check("every message has its time", W.withoutTime == nil, W.withoutTime)
	check("four lines in the console", W.console() == "[dump] Saving \"Harness: Game \u{1F4B0}\".\n"
		.. "[dump] Found " .. count .. " objects and 3 scripts.\n"
		.. "[dump] Done in 1 s. " .. count .. " objects, 3 of 3 scripts, 4 remotes.\n"
		.. "[dump] Folder: " .. W.root():sub(1, -2) .. "  (in the workspace folder of your executor)\n", W.console())
	check("two messages on the screen", #W.notes == 2 and W.notes[1]:find("^Saving \"Harness") ~= nil and W.notes[2]:find("^Done in 1 s%.") ~= nil,
		table.concat(W.notes, " | "))
	check("no players.txt and no rebuild.lua unless asked for", not W.has("players.txt") and not W.has("rebuild/rebuild.lua"))
	local result = W.start(W.env.DumpGame, { SnapshotPlayers = true })
	W.untilDone()
	check("DumpGame() makes another one", result.result ~= nil and result.result.ok and result.result.count == count and #W.dumps() == 2)
	check("SnapshotPlayers = true", has(W.file("players.txt"), "Tester\tuserId=1"))
	check("SnapshotPlayers = true: your name is in the summary", has(W.file("summary.txt"), "\nPlayer:  Tester\n"), W.file("summary.txt"))

	W = smallGame()
	W.env.getgenv = nil
	W.paste()
	check("without getgenv too", W.has("summary.txt") and has(W.console(), "Done in"), W.console())

	W = smallGame()
	W.env.GameDumperManual = true
	W.paste()
	check("GameDumperManual: it waits for DumpGame()", #W.dumps() == 0 and #W.log == 0 and type(W.env.DumpGame) == "function")
	W.paste()
	check("but only once", #W.dumps() == 1)

	W = smallGame()
	W.dump({ Notify = false, Log = false })
	check("Notify = false, Log = false: not a word", W.has("summary.txt") and #W.notes == 0 and #W.log == 0)

	W = smallGame()
	rawget(W.service("StarterGui"), "own").SetCore = function()
		error("SendNotification has not been registered by the CoreScripts")
	end
	local quiet = W.dump({}) or {}
	check("a message that cannot be shown stops nothing", quiet.ok == true and quiet.errors == 0)
end)

case("an executor that cannot save files", function()
	for missing, sentence in {
		writefile = "This executor cannot save files (writefile is missing). Nothing was saved.",
		appendfile = "This executor cannot save files (appendfile is missing). Nothing was saved.",
		["writefile makefolder"] = "This executor cannot save files (writefile, makefolder are missing). Nothing was saved.",
	} do
		local W = newWorld({ without = missing:split(" ") })
		W.paste()
		check("without " .. missing, W.console() == "[dump] " .. sentence .. "\n" and W.notes[1] == sentence and next(W.files) == nil, W.console())
	end
	local W = newWorld({ without = { "isfolder" } })
	W.paste()
	check("isfolder is not needed", has(W.console(), "Done in") and W.has("summary.txt"), W.console())

	W = smallGame()
	local attempts = 0
	W.disk = function()
		attempts += 1
		error("there is not enough space on the disk", 0)
	end
	local result = W.dump({}) or {}
	check("a disk that is full at the start is seen before anything is read", attempts == 1 and result.ok == false and result.count == 0, attempts)
	check("and the last line is FAILED", W.log[#W.log] == "[dump] FAILED: could not write to " .. W.root()
		.. " (there is not enough space on the disk). Is the disk full? Nothing was saved." and not has(W.console(), "Done"), W.console())
	check("on the screen too", has(W.notes[#W.notes], "Failed: could not write"))
	W.disk = nil
	check("the next dump works", (W.dump({}) or {}).ok == true)
end)

case("wrong options", function()
	local W = smallGame()
	local answers = {
		{ { DecompileScript = false }, "There is no option called DecompileScript. Did you mean DecompileScripts?" },
		{ { decompilescripts = false }, "There is no option called decompilescripts. Did you mean DecompileScripts?" },
		{ { Decompile = false }, "There is no option called Decompile. Did you mean DecompileScripts?" },
		{ { Rebuild = true }, "There is no option called Rebuild. Did you mean SaveRebuild?" },
		{ { Banana = 1 }, "There is no option called Banana." },
		{ "MyGame", "Options go in curly brackets, like this: DumpGame({ DecompileScripts = false })." },
		{ { YieldEvery = "x" }, "YieldEvery needs a number above 0, for example YieldEvery = 500." },
		{ { MaxDepth = 0 }, "MaxDepth needs a number above 0, for example MaxDepth = 96." },
		{ { SaveRebuild = 1 }, "SaveRebuild needs true or false." },
		{ { SkipClasses = "Decal" }, "SkipClasses needs curly brackets, for example SkipClasses = { Something = true }." },
		{ { OutputFolder = "d\u{E4}mps" }, "OutputFolder needs a name in quotes with plain letters, for example \"game dumps\"." },
		{ { Log = "print" }, "Log needs a function such as print, or false." },
	}
	for _, answer in answers do
		table.clear(W.log)
		local result = W.dump(answer[1]) or {}
		check(answer[2], W.console() == "[dump] " .. answer[2] .. " Nothing was saved.\n" and result.ok == false
			and result.reason == answer[2] .. " Nothing was saved.", W.console())
	end
	check("and nothing was saved", next(W.files) == nil)

	W = smallGame()
	W.source = SOURCE:gsub("DecompileScripts = true", "DecompileScripts = ture", 1)
	W.paste()
	check("a typing mistake in the settings of the file", W.console() == "[dump] DecompileScripts needs true or false. Nothing was saved.\n", W.console())
	W.source = SOURCE:gsub("DecompileScripts = true", "DecompileScript = true", 1)
	table.clear(W.log)
	W.paste()
	check("a name that was changed in the file", has(W.console(), "Did you mean DecompileScripts?") and next(W.files) == nil, W.console())
	W.source = SOURCE:gsub("DecompileScripts = true", "DecompileScripts = false", 1)
	W.paste()
	check("a setting that was changed in the file", W.has("summary.txt") and #W.decompiled == 0 and has(W.file("summary.txt"), "Scripts: switched off"),
		W.console())
	check("the last line does not count scripts then", W.console():find("Done in 1 s%. %d+ objects, 4 remotes%.\n") ~= nil, W.console())
end)

case("options count for one dump", function()
	local W = smallGame()
	W.dump({ DecompileScripts = false, SaveJSON = false, SkipServices = { CorePackages = false }, SkipClasses = { "Decal" }, OutputFolder = "game dumps/" })
	check("they are used", #W.decompiled == 0 and #W.list("scripts") == 0 and not W.has("data/nodes.ndjson")
		and has(W.file("tree.txt"), "RoactLib") and has(W.file("tree.txt"), "Logo [Decal] (skipped)"))
	W.spend(2)
	W.dump()
	check("and gone in the next dump", #W.decompiled == 3 and #W.records() > 0 and not has(W.file("tree.txt"), "RoactLib")
		and has(W.file("tree.txt"), "Logo [Decal] #"), #W.decompiled .. " scripts")
end)

case("one dump at a time", function()
	local W = newWorld()
	for i = 1, 1000 do
		rawset(newInstance("Folder", "Thing" .. i, W.service("Workspace")), "slow", 0.02)
	end
	W.env.GameDumperManual = true
	W.paste()
	W.env.GameDumperManual = nil
	local first = W.start(W.env.DumpGame)
	W.untilDone(function()
		return W.now() > 9
	end)
	table.clear(W.log)
	local second = W.start(W.env.DumpGame)
	W.paste() -- and somebody presses Execute once more. Waits for all three
	local sentence = W.log[1]
	check("the second one says so", second.done and second.result.ok == false and sentence:find("^%[dump%] A dump is already running %(%d+ %%%)%. Wait until it says Done%.$") ~= nil,
		sentence)
	check("a second paste too", W.log[2] == sentence, W.log[2])
	local records, broken = W.records()
	check("one folder, and nothing is mixed", #W.dumps() == 1 and first.result.ok and #records == first.result.count and broken == 0, #W.dumps() .. " folders")
	check("after that the next one starts", (W.dump({ MaxInstances = 50 }) or {}).ok == true and #W.dumps() == 2)

	-- a dump that died without a word, for example with an executor that was closed
	W = smallGame()
	W.env.GameDumperRunning = { beat = W.now(), percent = 43 }
	local result = W.dump({}) or {}
	check("a dead one blocks", result.ok == false and W.log[1] == "[dump] A dump is already running (43 %). Wait until it says Done.", W.log[1])
	W.spend(59)
	check("for 60 seconds", (W.dump({}) or {}).ok == false)
	W.spend(2)
	check("and not longer", (W.dump({}) or {}).ok == true)

	-- a dump that was away for over a minute wakes up in the middle of the next one
	W = newWorld()
	for i = 1, 400 do
		rawset(newInstance("Folder", "Thing" .. i, W.service("Workspace")), "slow", 0.1)
	end
	W.dumper = W.load()
	local wait, away = W.env.task.wait, false
	W.env.task.wait = function(seconds)
		local long = W.now() > 5 and not away
		away = away or long
		return wait(long and 80 or seconds)
	end
	W.start(W.dumper.Run)
	W.untilDone(function()
		return W.now() > 70
	end)
	local newer = W.start(W.dumper.Run)
	W.untilDone(function()
		return newer.done
	end)
	records, broken = W.records()
	check("the older one gives up, the newer one is whole", newer.result ~= nil and newer.result.ok and #records == newer.result.count and broken == 0
		and W.now() > 85, #records .. " records, " .. W.now() .. " s")
	check("the older one says NOT FINISHED", has(W.files[W.dumps()[1] .. "/summary.txt"], "NOT FINISHED"))
end)

case("the game has not loaded yet", function()
	local W = newWorld({ title = "Lantern Harbor" })
	local loaded = false
	rawget(W.game, "own").IsLoaded = function()
		return loaded
	end
	W.onFrame = function()
		if not loaded and W.now() > 12 then
			loaded = true
			build(W.service("Workspace"), { { "Part", "Late" } })
		end
	end
	local result = W.paste()
	check("it waits", W.record("Late").Id ~= nil and result ~= nil, W.console())
	check("and says so", W.log[1] == "[dump] The game is still loading. Waiting for it, 60 seconds at most." and W.log[2] == "[dump] Still waiting."
		and W.log[#W.log - 1]:find("^%[dump%] Done in 1%d s%.") ~= nil, W.console())

	W = smallGame()
	rawget(W.game, "own").IsLoaded = function()
		return false
	end
	W.dump({})
	check("60 seconds at most", W.now() > 60 and W.now() < 65 and has(W.file("summary.txt"), "the game never finished loading"), W.now())

	W = newWorld()
	rawset(W.game, "children", {})
	result = W.dump({}) or {}
	check("no objects is a failed dump", result.ok == false and W.log[#W.log] == "[dump] FAILED: the game has no objects. Wait until you are in the game, then run it again.",
		W.console())
	check("and the summary says it", has(W.file("summary.txt"), "Status:  FAILED: the game has no objects"))
end)

case("how far it is", function()
	-- "17 %  Workspace  about 25 seconds left" -> { at, percent, where, left }
	local function progress(W)
		local found = {}
		for i, line in W.log do
			local percent, where, left = line:match("^%[dump%] (%d+) %%  (.-)  (.+)$")
			if percent then
				table.insert(found, { at = W.logAt[i], percent = tonumber(percent), where = where, left = left })
			end
		end
		return found, W.logAt[#W.log]
	end
	local function judge(name, W, place, least, off)
		off = off or 4
		local lines, ended = progress(W)
		local rising, inTime, closeEnough, worst = true, true, true, 0
		for i, line in lines do
			local before = lines[i - 1]
			if before then
				rising = rising and line.percent >= before.percent
				inTime = inTime and line.at - before.at < 6
			end
			local minutes, rest = line.left:match("^about (%d+) minutes?(.*) left$")
			local seconds = tonumber(line.left:match("^about (%d+) seconds left$"))
				or minutes and tonumber(minutes) * 60 + (tonumber(rest:match("^ (%d+) seconds$")) or 0) or 0
			if seconds > 0 then
				worst = math.max(worst, math.abs(seconds - (ended - line.at)))
			elseif line.left == "almost done" then
				worst = math.max(worst, ended - line.at)
			else
				closeEnough = false
			end
		end
		check(name .. ": a line every 5 seconds", #lines >= (least or 5) and inTime and lines[1].at < 6, #lines)
		check(name .. ": the percent only goes up", rising and lines[#lines].percent > 70 and lines[#lines].percent < 100)
		check(name .. ": the time is right to " .. off .. " seconds", closeEnough and worst < off, worst)
		check(name .. ": it says where it is", lines[2].where == place, lines[2].where)
	end

	local W = threeScripts()
	for i = 1, 2000 do
		rawset(newInstance("Folder", "Thing" .. i, W.service("Workspace")), "slow", 0.02)
	end
	W.dump({})
	judge("slow objects", W, "Workspace")

	W = newWorld()
	for i = 1, 400 do
		newInstance("ModuleScript", "Module" .. i, W.service("ReplicatedStorage"))
	end
	local decompile = W.env.decompile
	W.env.decompile = function(inst)
		W.env.task.wait(0.1)
		return decompile(inst)
	end
	W.dump({ DecompileAtOnce = 1 })
	judge("slow scripts", W, "scripts, " .. ((progress(W)[2] or { where = "" }).where:match("%d+") or "?") .. " of 400")

	-- like a live dump of 23 seconds that said "about 50 seconds left" after 5: the objects slow the scripts down in the
	-- first seconds, and the last fifth of the scripts are copies of the first ones. perByte = 0 is Potassium: one frame for each
	for _, try in {
		{ name = "one at a time", atOnce = 1, count = 1200, objects = 6, perByte = 0, off = 4 },
		{ name = "16 at once", atOnce = 16, count = 9000, objects = 14, perByte = 0, off = 4 },
		{ name = "slow for large scripts", atOnce = 1, count = 590, objects = 6, perByte = 1.4e-6, off = 8 },
	} do
		W = newWorld()
		local each = try.objects / (300 + try.count)
		for i = 1, 300 do
			rawset(newInstance("Folder", "Thing" .. i, W.service("Workspace")), "slow", each)
		end
		local size, originals = {}, try.count * 0.8
		for i = 1, try.count do
			local name = "Module" .. i
			rawset(newInstance("ModuleScript", name, W.service("ReplicatedStorage")), "slow", each)
			size[name] = i > originals and size["Module" .. i - originals] or 2000 + (i * 7919) % 40000
		end
		W.env.getscriptbytecode = function(inst)
			local n = tonumber(inst.Name:match("%d+"))
			return ("%d "):format(n > originals and n - originals or n) .. ("x"):rep(size[inst.Name])
		end
		W.env.decompile = function(inst)
			W.env.task.wait(size[inst.Name] * try.perByte)
			return "-- " .. inst.Name
		end
		W.dump({ DecompileAtOnce = try.atOnce })
		judge("like a live dump, " .. try.name, W, (progress(W)[2] or {}).where, 3, try.off)
	end
end)

case("the last lines", function()
	local W = threeScripts()
	W.env.decompile = function()
		error("decompiler says no", 0)
	end
	W.env.getscriptbytecode = nil
	W.dump({})
	check("a decompiler that fails for every script", W.console():find("%d objects, 0 of 3 scripts, 0 remotes%.\n") ~= nil, W.console())
	check("the reason stands above it", has(W.console(), "[dump] Problem, 3 times: script without source, for example ReplicatedStorage.Module1 (decompiler says no)\n[dump] Done in"),
		W.console())

	W = threeScripts()
	W.scriptSource.Module2 = "-- Empty bytecode"
	W.dump({})
	check("a script without code is normal", has(W.console(), "[dump] 1 script has no code on the client. That is normal.\n[dump] Done in 1 s. ")
		and has(W.console(), "2 of 3 scripts"), W.console())
end)

case("summary.txt", function()
	local W = threeScripts()
	W.dump({})
	local text = W.file("summary.txt")
	check("the top: title, date, counts, status", text:find("^Lantern Harbor\nSaved on %d%d%d%d%-%d%d%-%d%d at %d%d:%d%d, took 1 s\n"
		.. "%d+ objects, 3 of 3 scripts, 0 remotes, 0 asset ids\nStatus:  complete\n") ~= nil, text)
	check("what to open first", has(text, "\nWHAT TO OPEN FIRST\n  tree.txt             every object") and has(text, "\n  data/nodes.ndjson") and not has(text, "players.txt"), text)
	for _, line in {
		"GameDumper v1%.1%.0", "Title:   Lantern Harbor", "Name:    Ugc", "PlaceId: 123456", "GameId:  777", "PlaceVersion: 42", "Creator: 98765 %(Group%)",
		"Player:  not saved, SnapshotPlayers is off", "Streaming: on%.[^\n]*", "Skipped: %-", "Instances: %d+", "Errors: 0", "Duration: %d+%.%d%ds", "Decompiler: true",
		"Date:    %d+%-%d+%-%d+ %d+:%d+:%d+", "Time per step: list [%d%.]+ s, read [%d%.]+ s, waiting for scripts [%d%.]+ s, index [^\n]*",
	} do
		check("a line " .. line:match("^[%a ]+"), text:find("\n" .. line .. "\n") ~= nil, text)
	end
	for _, key in { "Name", "PlaceId", "Player", "Creator", "Instances", "Errors" } do
		check("only one line starts with " .. key, select(2, text:gsub("\n" .. key .. ":", "")) == 1)
	end
	check("it is the last file", W.order[#W.order] == W.root() .. "summary.txt", W.order[#W.order])

	W = smallGame()
	W.dump({ SaveTextProps = false, CollectAssets = false, SaveRebuild = true })
	text = W.file("summary.txt")
	check("only files that exist are named", not has(text, "data/props.txt") and not has(text, "assets.txt") and has(text, "rebuild/rebuild.lua"), text)
	check("services that were left out", has(text, "\nSkipped: CorePackages\n"), text)
	local withJob = {}
	for path, data in W.files do
		if type(data) == "string" and has(data, "job-abc") then
			table.insert(withJob, path)
		end
	end
	check("the job id is in no file", #withJob == 0, table.concat(withJob, " "))
end)

--------------------------------------------------------------------------------
-- two passes
--------------------------------------------------------------------------------

case("references and equal names", function()
	local W = newWorld()
	local workspace, storage = W.service("Workspace"), W.service("ReplicatedStorage")
	-- two that point at each other: in any order one of them comes later
	local one, other = newInstance("ObjectValue", "One", workspace), newInstance("ObjectValue", "Other", storage)
	one.Value, other.Value = other, one
	for i = 1, 2 do
		build(workspace, { { "Folder", "Twin", {}, { { "Part", "Child" .. i } } } })
	end
	W.dump({})
	check("a value may point to a later object", W.record("One").Props.Value == "resolve(" .. tostring(W.record("Other").Id) .. ")"
		and W.record("Other").Props.Value == "resolve(" .. tostring(W.record("One").Id) .. ")",
		tostring(W.record("One").Props.Value) .. " and " .. tostring(W.record("Other").Props.Value))
	local child1, child2 = W.record("Child1"), W.record("Child2")
	check("equal siblings keep their own children", child1.ParentId ~= nil and child2.ParentId == child1.ParentId + 2
		and child1.ParentId == child1.Id - 1 and child2.ParentId == child2.Id - 1, child1.ParentId)

	local tree = W.file("tree.txt")
	local order = {}
	for name in tree:gmatch("\n(%S+) %[") do
		table.insert(order, name)
	end
	check("services in the order of the Explorer", table.concat(order, " "):find("^Workspace Players ReplicatedStorage") ~= nil, table.concat(order, " "))
	check("children in the order of the game", (tree:find("One", 1, true) or 1e9) < (tree:find("Child1", 1, true) or 0)
		and (tree:find("Child1", 1, true) or 1e9) < (tree:find("Child2", 1, true) or 0))
end)

case("objects that move during the dump", function()
	local W = newWorld()
	local workspace, storage = W.service("Workspace"), W.service("ReplicatedStorage")
	local first, second = newInstance("Part", "First", workspace), newInstance("Part", "Second", storage)
	for i = 1, 20 do
		newInstance("Folder", "Filler" .. i, workspace)
		newInstance("Folder", "Filler" .. i, storage)
	end
	W.onFrame = function()
		if W.frames == 15 then
			first.Parent, second.Parent = storage, workspace
		end
	end
	W.dump({ YieldEvery = 1 })
	local times = { First = 0, Second = 0 }
	for _, record in W.records() do
		if times[record.Name] then
			times[record.Name] += 1
		end
	end
	check("no object is listed twice", times.First <= 1 and times.Second <= 1 and times.First + times.Second > 0, times.First .. " and " .. times.Second)
end)

case("the game is closed in the slow part", function()
	local W = smallGame()
	W.killed = function()
		return #W.decompiled > 0
	end
	W.dump({ YieldEvery = 1 })
	check("the dump did not finish", not W.finished)
	check("tree.txt is complete", has(W.file("tree.txt"), "Door1 [Model]") and has(W.file("tree.txt"), "Config [ModuleScript]"))
	check("remotes.txt is complete", has(W.file("remotes.txt"), "RemoteFunction\t-\tReplicatedStorage.GetStats"))
	check("interesting/ is complete", has(W.file("interesting/ProximityPrompt.txt"), "ReplicatedStorage.Talk"))
	check("summary.txt says so", has(W.file("summary.txt"), "NOT FINISHED") and has(W.file("summary.txt"), "PlaceId: 123456"))

	-- 1,500 objects that take 10 ms each, closed after 12 s: far less than one piece of FlushBytes
	W = newWorld()
	for i = 1, 1500 do
		rawset(newInstance("Folder", "Slow" .. i, W.service("Workspace")), "slow", 0.01)
	end
	W.killed = function()
		return W.now() > 12
	end
	W.dump({ YieldEvery = 10 })
	-- 10 objects take 0.13 s, so 400 objects are the work of 5 s
	check("at most 5 seconds are lost", #W.records() > 400, #W.records() .. " records on disk")
end)

case("skipped services", function()
	local W = smallGame()
	W.service("CorePackages").Name = "x9"
	build(W.service("Stats"), { { "Folder", "Counter" } })
	local result = W.dump({}) or {}
	check("CorePackages with another name is skipped too", not table.find(W.decompiled, "RoactLib"), table.concat(W.decompiled, " "))
	local tree = W.file("tree.txt")
	check("a skipped service is one line in tree.txt", has(tree, "\nx9 [CorePackages] (skipped)\n") and not has(tree, "RoactLib"))
	check("Stats is skipped", not has(tree, "Counter"))
	check("every other line of tree.txt has an id", select(2, tree:gsub("%] #%d+\n", "\n")) == result.count, result.count)
	W.dump({ SkipServices = { CorePackages = false } })
	check("CorePackages can be taken back in", table.find(W.decompiled, "RoactLib") ~= nil)
end)

--------------------------------------------------------------------------------
-- properties
--------------------------------------------------------------------------------

local function promptGame(count)
	local W = newWorld()
	local workspace = W.service("Workspace")
	newInstance("ProximityPrompt", "Plain", workspace)
	newInstance("ProximityPrompt", "Changed", workspace, { HoldDuration = 1.5, MaxActivationDistance = 25, ActionText = "Open" })
	build(workspace, {
		{ "Frame", "Bar", { ZIndex = 7 }, { { "NumberValue", "Value", { Value = 3 } } } },
		{ "NewestThing", "Odd", { Glow = 5 } },
	})
	-- the first Model of the game has its main part under the name of the property
	local model = newInstance("Model", "Car", workspace)
	model.PrimaryPart = newInstance("Part", "PrimaryPart", model)
	for i = 1, count or 0 do
		newInstance(i % 2 == 0 and "Part" or "Frame", "Filler" .. i, workspace)
	end
	return W
end

case("properties", function()
	local shapes = {
		["a list"] = function(inst)
			local names = {}
			for name in rawget(inst, "props") do
				table.insert(names, name)
			end
			return names
		end,
		["name and value"] = function(inst)
			return table.clone(rawget(inst, "props"))
		end,
		["an error"] = function()
			error("not supported")
		end,
		["missing"] = false,
	}
	for shape, fn in shapes do
		local W = promptGame()
		W.env.getproperties = fn or nil
		W.dump({})
		local prompt = W.record("Changed").Props
		check("getproperties is " .. shape .. ": a prompt has its settings",
			prompt.HoldDuration == "1.5" and prompt.MaxActivationDistance == "25" and prompt.ActionText == "\"Open\"")
		check("getproperties is " .. shape .. ": a child is no property", W.record("Bar").Props.Value == nil, W.record("Bar").Props.Value)
		if shape == "a list" or shape == "name and value" then
			check("getproperties is " .. shape .. ": used for a class that is not in the list", W.record("Odd").Props.Glow == "5")
		end
	end

	local W = promptGame()
	W.dump({})
	check("a property that holds a child of the same name stays", W.record("Car").Props.PrimaryPart == "resolve(" .. tostring(W.record("PrimaryPart").Id) .. ")")
	check("a value that is the default is left out", W.record("Bar").Props.ZIndex == "7" and W.record("Plain").Props.HoldDuration == nil
		and #W.record("Plain").Path == 2)
	check("the old names are always written", W.record("Plain").Props.Enabled == "true" and W.record("Plain").Props.Archivable == "true")
	check("a class that cannot be made has everything", W.record("Tester").Props.UserId == "1")
	check("summary names the source", has(W.file("summary.txt"), "Properties from: built-in list"), W.file("summary.txt"))

	W = promptGame()
	W.dump({ AllProperties = false })
	check("AllProperties = false gives the short list", W.record("Changed").Props.HoldDuration == nil and W.record("Changed").Props.Enabled == "true"
		and has(W.file("summary.txt"), "Properties from: the short list"))

	local failed = {}
	for i, count in { 100, 2000 } do
		W = promptGame(count)
		W.dump({})
		failed[i] = reads.failed
	end
	check("failed reads grow with the classes, not with the objects", failed[2] - failed[1] < 20, failed[1] .. " and " .. failed[2])

	-- objects that may not be read must not spoil their class
	W = promptGame(50)
	local locked = setmetatable({ Name = false }, { __index = function() return true end })
	for i = 1, 4 do
		rawset(W.service("Workspace"):FindFirstChild("Filler" .. i), "locked", locked)
	end
	rawset(W.service("Workspace"):FindFirstChild("Filler10"), "locked", { Transparency = true })
	W.dump({})
	check("one unreadable property costs only itself", W.record("Filler10").Props.Size ~= nil and W.record("Filler10").Props.Transparency == nil
		and W.record("Filler12").Props.Transparency == "0")
	check("and is named", has(W.file("summary.txt"), "     1  property not readable\n        Workspace.Filler10.Transparency (The current thread cannot read"),
		W.file("summary.txt"))

	-- 200 frames, some of them refuse Rotation and Size. Returns how many were saved with each, and the summary
	local function frames(refuses)
		W = newWorld()
		for i = 1, 200 do
			local frame = newInstance("Frame", "Bar" .. i, W.service("Workspace"), { Rotation = 5, Size = 7 })
			if refuses(i) then
				rawset(frame, "locked", { Rotation = true, Size = true })
			end
		end
		W.dump({})
		local rotation, size = 0, 0
		for _, record in W.records() do
			rotation += record.Props.Rotation and 1 or 0
			size += record.Props.Size and 1 or 0
		end
		return rotation, size, W.file("summary.txt")
	end
	local rotation, size, text = frames(function(i)
		return i == 1
	end)
	check("the first object does not decide for the others", rotation == 199 and size == 199 and has(text, "     2  property not readable"), rotation .. " and " .. size)
	rotation, size, text = frames(function(i)
		return i % 20 == 0
	end)
	check("ten bad ones among 200 cost only themselves", rotation == 190 and size == 190 and has(text, "    20  property not readable")
		and not has(text, "given up"), rotation .. " and " .. size)
	rotation, size, text = frames(function()
		return true
	end)
	check("a property that nobody gives is given up after three", rotation == 0 and reads.failed < 1000 and has(text, "     6  property not readable")
		and has(text, "     2  property given up"), text)
end)

--------------------------------------------------------------------------------
-- scripts
--------------------------------------------------------------------------------

local function scriptGame(count, setup)
	local W = newWorld(setup)
	for i = 1, count do
		newInstance("ModuleScript", "Module" .. i, W.service("ReplicatedStorage"))
	end
	return W
end

case("a decompiler that hangs", function()
	local W = scriptGame(12)
	local decompile = W.env.decompile
	W.env.decompile = function(inst)
		if tonumber(inst.Name:match("%d+")) % 3 ~= 0 then
			table.insert(W.decompiled, inst.Name)
			W.env.task.wait(1e9)
		end
		return decompile(inst)
	end
	W.dump({})
	local kinds = { lua = 0, luac = 0 }
	for _, name in W.list("scripts") do
		kinds[name:match("%.(%w+)$")] += 1
	end
	check("the dump ends", W.finished == true)
	check("every script has a file", kinds.lua == 4 and kinds.luac == 8, kinds.lua .. " + " .. kinds.luac)
	check("the bytecode is what the executor gave", has(table.concat(W.list("scripts"), " "), "_Module1.luac")
		and W.file("scripts/" .. W.record("Module1").Id .. "_Module1.luac") == "\3code of ReplicatedStorage.Module1")
	check("the summary names it", has(W.file("summary.txt"), "script took too long"), W.file("summary.txt"))

	W = scriptGame(40)
	W.env.decompile = function(inst)
		table.insert(W.decompiled, inst.Name)
		W.env.task.wait(1e9)
	end
	W.dump({})
	check("after three in a row the decompiler is left alone", #W.decompiled == 3 and #W.list("scripts") == 40, #W.decompiled .. " calls")
	check("ScriptTimeout is 20 seconds", W.now() > 60 and W.now() < 70, W.now())
end)

case("copies, empty scripts, errors", function()
	local W = scriptGame(12)
	W.env.getscriptbytecode = function(inst)
		return "\3same code " .. tonumber(inst.Name:match("%d+")) % 3
	end
	W.dump({})
	local files, texts = W.list("scripts"), {}
	for _, name in files do
		texts[W.file("scripts/" .. name)] = true
	end
	local different = 0
	for _ in texts do
		different += 1
	end
	check("the same bytecode is decompiled once", #W.decompiled == 3, #W.decompiled)
	check("every copy has a file with the same bytes", #files == 12 and different == 3, #files .. " files, " .. different .. " texts")

	W = scriptGame(60)
	W.dump({ DecompileAtOnce = 1 })
	check("DecompileAtOnce = 1", W.mostAtOnce == 1 and #W.decompiled == 60, W.mostAtOnce)
	W = scriptGame(60)
	W.dump({ DecompileAtOnce = 4 })
	check("DecompileAtOnce = 4", W.mostAtOnce == 4 and #W.list("scripts") == 60, W.mostAtOnce)
	W = scriptGame(400)
	W.dump({})
	check("up to 16 by itself, every script once", W.mostAtOnce == 16 and #W.decompiled == 400 and #W.list("scripts") == 400, W.mostAtOnce)
	local fast = W.now()
	W = scriptGame(400)
	W.dump({ DecompileAtOnce = 1 })
	check("that is at least 3 times as fast", W.now() > fast * 3, W.now() / fast)

	-- one after the other inside the decompiler: more at once helps nothing, so it stays at few
	W = scriptGame(300)
	local freeAt, calls, many = 0, 0, 0
	W.env.decompile = function(inst)
		calls += 1
		freeAt = math.max(freeAt, W.now()) + 0.05
		local last = freeAt
		many = math.max(many, (last - W.now()) / 0.05)
		W.env.task.wait(last - W.now())
		return "-- " .. inst.Name
	end
	W.dump({})
	check("a decompiler that takes one at a time gets no queue", calls == 300 and many < 2.5 and W.now() < 300 * 0.05 * 1.25, many .. " waiting, " .. W.now() .. " s")

	-- a decompiler that never waits: one at a time, and the game keeps its frames
	W = scriptGame(200)
	W.env.decompile = function(inst)
		W.spend(0.02)
		return "-- " .. inst.Name
	end
	W.dump({})
	check("a decompiler that does not wait does not freeze the game", #W.list("scripts") == 200 and W.longestHold < 0.12, W.longestHold)

	-- it fails as soon as two are asked at once: back to one, and nothing is lost for long
	W = scriptGame(300)
	local inside, failed = 0, 0
	W.env.decompile = function(inst)
		inside += 1
		local busy = inside > 1
		W.env.task.wait()
		inside -= 1
		if busy then
			failed += 1
			error("busy", 0)
		end
		return "-- " .. inst.Name
	end
	W.dump({})
	check("a decompiler that refuses two at once", failed <= 12 and #W.list("scripts") == 300 and not has(table.concat(W.list("scripts"), " "), ".luac"), failed .. " refused")

	W = scriptGame(30)
	W.env.getscriptbytecode = function(inst)
		return inst.Name == "Module1" and "\3code" or nil
	end
	W.env.decompile = function(inst)
		table.insert(W.decompiled, inst.Name)
		return inst.Name == "Module1" and "-- code" or "-- Empty bytecode"
	end
	local result = W.dump({}) or {}
	check("no bytecode: believed after three", #W.decompiled == 4 and #W.list("scripts") == 30, #W.decompiled)
	check("no bytecode is no error", result.errors == 0 and has(W.file("summary.txt"), "29 without bytecode"))

	W = scriptGame(5)
	W.env.decompile = function()
		error("decompiler says no")
	end
	result = W.dump({}) or {}
	check("a decompiler that throws is counted", result.errors == 5 and has(W.file("summary.txt"), "decompiler says no"), result.errors)
	check("and the bytecode is saved", #W.list("scripts") == 5 and W.list("scripts")[1]:find("%.luac$") ~= nil)

	W = scriptGame(5, { without = { "decompile", "getscriptbytecode" } })
	result = W.dump({}) or {}
	check("scripts without any source are counted", (result.errors or 0) >= 5 and has(W.file("summary.txt"), "script without source"), result.errors)

	W = scriptGame(5)
	W.env.decompile_script, W.env.decompile = W.env.decompile, nil
	W.dump({})
	check("decompile_script is used too", #W.decompiled == 5)
end)

-- Nobody knows how getscriptbytecode behaves in every executor. When it gives nothing, the decompiler has to be asked
case("a getscriptbytecode that does not work", function()
	-- server scripts come first, because Workspace does. Then one client script, then the modules
	local function mixedGame()
		local W = newWorld()
		for i = 1, 5 do
			newInstance("Script", "Server" .. i, W.service("Workspace"))
			W.scriptSource["Server" .. i] = "-- Empty bytecode"
		end
		newInstance("LocalScript", "Client", W.service("Workspace"))
		for i = 1, 3 do
			newInstance("Script", "ClientToo" .. i, W.service("Workspace"), { RunContext = "Enum.RunContext.Client" })
		end
		for i = 1, 40 do
			newInstance("ModuleScript", "Module" .. i, W.service("ReplicatedStorage"))
		end
		return W
	end
	local function readable(W)
		local count = 0
		for _, name in W.list("scripts") do
			count += W.file("scripts/" .. name):find("^%-%- decompiled") and 1 or 0
		end
		return count
	end
	for name, fn in {
		["throws"] = function()
			error("not supported")
		end,
		["returns nothing"] = function() end,
		["returns an empty text"] = function()
			return ""
		end,
		["works for LocalScripts only"] = function(inst)
			return inst.ClassName == "LocalScript" and "\3code" or nil
		end,
	} do
		local W = mixedGame()
		W.env.getscriptbytecode = fn
		local result = W.dump({}) or {}
		check("it " .. name .. ": every source is saved", readable(W) == 44 and result.errors == 0, readable(W) .. " of 44")
	end

	local W = mixedGame()
	for i = 6, 30 do
		newInstance("Script", "Server" .. i, W.service("Lighting"))
		W.scriptSource["Server" .. i] = "-- Empty bytecode"
	end
	local bytecode = W.env.getscriptbytecode
	W.env.getscriptbytecode = function(inst)
		return not inst.Name:find("^Server") and bytecode(inst) or nil
	end
	W.dump({})
	check("it works: 25 of the 30 server scripts are believed to be empty", readable(W) == 44 and #W.decompiled == 49, #W.decompiled)

	W = scriptGame(40)
	W.env.getscriptbytecode = function() end
	local calls = 0
	W.env.decompile = function(inst)
		calls += 1
		if calls <= 3 then
			error("busy")
		end
		return "-- decompiled " .. inst.Name
	end
	local result = W.dump({}) or {}
	check("a decompiler that throws three times has not said that a script is empty", readable(W) == 37 and result.errors == 3, readable(W) .. " of 37")
end)

case("a decompiler that is slow", function()
	local W = scriptGame(40)
	-- the third is the first of two copies
	W.env.getscriptbytecode = function(inst)
		return "\3" .. (inst.Name == "Module30" and "Module3" or inst.Name)
	end
	local decompile = W.env.decompile
	W.env.decompile = function(inst)
		W.env.task.wait(inst.Name == "Module3" and 25 or 1)
		return decompile(inst)
	end
	W.dump({})
	local id, copy = tostring(W.record("Module3").Id), tostring(W.record("Module30").Id)
	check("a text that comes after ScriptTimeout is saved", has(W.file("scripts/" .. id .. "_Module3.lua"), "-- decompiled")
		and has(W.file("scripts/" .. copy .. "_Module30.lua"), "-- decompiled") and W.has("scripts/" .. id .. "_Module3.luac"), table.concat(W.list("scripts"), " "))
	check("and counted", has(W.file("summary.txt"), "Scripts: 40 of 40 readable") and has(W.file("scripts.txt"), id .. "_Module3.lua\t"), W.file("summary.txt"))

	W = scriptGame(12)
	decompile = W.env.decompile
	W.env.decompile = function(inst)
		W.env.task.wait(25)
		return decompile(inst)
	end
	W.dump({})
	-- the last one is given up when nothing else is left to do
	check("one that needs 25 s for each is asked until the end", #W.decompiled >= 11 and has(W.file("summary.txt"), "Scripts: 11 of 12 readable"), W.file("summary.txt"))
end)

--------------------------------------------------------------------------------
-- pauses
--------------------------------------------------------------------------------

case("the game keeps running", function()
	local function bigGame()
		local W = scriptGame(300)
		for i = 1, 3000 do
			newInstance(i % 2 == 0 and "Part" or "Frame", "Thing" .. i, W.service("Workspace"))
		end
		return W
	end
	local W = bigGame()
	W.dump({ SaveRebuild = true })
	check("never held for 0.15 s", W.longestHold < 0.15, W.longestHold)

	W = bigGame()
	W.env.decompile = function() -- one that does not wait for a frame
		W.spend(0.018)
		return "-- code"
	end
	W.dump({})
	check("not by a decompiler that blocks either", W.longestHold < 0.15, W.longestHold)

	W = newWorld()
	for i = 1, 1000 do
		newInstance("Folder", "Thing" .. i, W.service("Workspace"))
	end
	W.dump({ YieldEvery = 10 })
	check("YieldEvery still works", W.frames >= 100, W.frames)

	-- a getgenv() that holds only the functions of the executor. In Roblox _G is empty, and task is a global
	W = newWorld()
	for i = 1, 1000 do
		newInstance("Folder", "Thing" .. i, W.service("Workspace"))
	end
	local own = { writefile = W.env.writefile, appendfile = W.env.appendfile, makefolder = W.env.makefolder, GameDumperManual = true }
	W.env.getgenv = function()
		return own
	end
	W.env._G = {}
	W.dump({ YieldEvery = 10 })
	check("also when getgenv() does not have task", W.frames >= 100 and has(W.file("summary.txt"), "Errors: 0"), W.frames .. " frames")

	W = smallGame()
	W.env.task = nil
	local result = W.dump({}) or {}
	check("without any task the dump is whole, and says what that means", result.ok == true and has(W.file("summary.txt"), "no task library")
		and #W.list("scripts") == 3, W.console())
end)

--------------------------------------------------------------------------------
-- records and text
--------------------------------------------------------------------------------

case("records never get lost", function()
	local W = newWorld({ without = { "gettags" } })
	local workspace = W.service("Workspace")
	local all = {}
	for byte = 0, 255 do
		all[byte + 1] = string.char(byte)
	end
	local everyByte = table.concat(all)
	local host = newInstance("Folder", "Host", workspace)
	host:SetAttribute("Level", 5)
	host:SetAttribute("Title", "caf\u{E9}")
	host:SetAttribute("Spot", roblox.Vector3.new(1, 2, 3))
	host:SetAttribute("Tint", roblox.Color3.fromRGB(255, 148, 98))
	host:SetAttribute("Endless", math.huge)
	host:SetAttribute("NotANumber", 0 / 0)
	host:SetAttribute("Curve", "\0\0 A\28\132\191")
	host:SetAttribute("Every", everyByte)
	host:SetAttribute("OneFive", "\0015")
	host:AddTag("Zone")
	host:AddTag("With \"quotes\"")
	local noAttrs = newInstance("Folder", "NoAttrs", workspace)
	noAttrs:AddTag("Kept")
	rawset(noAttrs, "attributes", NIL)
	newInstance("TextLabel", "Price", workspace, { Text = "5 \u{20AC}\nnow" })
	newInstance("Frame", "Tinted", workspace, { BackgroundColor3 = roblox.Color3.fromRGB(12, 34, 56) })
	newInstance("Frame", "Between", workspace, { BackgroundColor3 = roblox.Color3.new(0.1234, 0, 1) })
	newInstance("Folder", "Two\nLines\tand a tab", workspace)
	newInstance("RemoteEvent", "Bad\nRemote", workspace)
	newInstance("Folder", "zero\0byte", workspace)
	local result = W.dump({ SaveRebuild = true }) or {}

	local records, broken = W.records()
	check("every object has a record", broken == 0 and #records == result.count, broken .. " broken of " .. tostring(result.count))
	local record = W.record("Host")
	local other = record.AttributeValues or {}
	check("plain attributes stay as they were", record.Attributes.Level == 5 and record.Attributes.Title == "caf\u{E9}")
	check("the others are in AttributeValues", value(other.Spot or "") == roblox.Vector3.new(1, 2, 3) and other.Tint == "Color3.fromRGB(255, 148, 98)"
		and other.Endless == "math.huge" and other.NotANumber == "(0/0)" and value(other.Curve or "") == "\0\0 A\28\132\191")
	check("tags without gettags", record.Tags ~= nil and record.Tags[1] == "Zone" and record.Tags[2] == "With \"quotes\"")
	check("no Tags key when there are none", W.record("Price").Tags == nil and W.record("Price").Id ~= nil)
	check("attributes that cannot be read cost only themselves", W.record("NoAttrs").Id ~= nil and has(W.file("summary.txt"), "record without attributes"))

	local props = W.file("data/props.txt")
	check("all 256 bytes read back", value(props:match("\nAttribute Every = ([^\n]*)") or "") == everyByte)
	check("byte 1 in front of a digit reads back", value(props:match("\nAttribute OneFive = ([^\n]*)") or "") == "\0015")
	check("other alphabets stay readable", has(props, "Text = \"5 \u{20AC}\\nnow\""))
	check("whole colours as fromRGB, others exact", W.record("Tinted").Props.BackgroundColor3 == "Color3.fromRGB(12, 34, 56)"
		and value(W.record("Between").Props.BackgroundColor3) == roblox.Color3.new(0.1234, 0, 1))

	check("a line break in a name stays on its line", has(W.file("tree.txt"), "  Two\\nLines\\tand a tab [Folder] #")
		and has(W.file("remotes.txt"), "Workspace.Bad\\nRemote") and has(W.file("interesting/RemoteEvent.txt"), "Workspace.Bad\\nRemote\tRemoteEvent\n"))
	check("the record has the real name", W.record("Two\nLines\tand a tab").Id ~= nil)
	local withZero = {}
	for path, data in W.files do
		if type(data) == "string" and has(data, "\0") then
			table.insert(withZero, path)
		end
	end
	check("no file has a zero byte", #withZero == 0, table.concat(withZero, " "))
end)

--------------------------------------------------------------------------------
-- problems are named
--------------------------------------------------------------------------------

case("problems", function()
	local function flatGame(count)
		local W = newWorld()
		for i = 1, count do
			newInstance("Folder", "Thing" .. i, W.service("Workspace"))
		end
		return W
	end
	local W = flatGame(6000)
	local written, attempts = 0, 0
	W.disk = function(_, data)
		written += #data
		if written > 1.5e6 then
			attempts += 1
			error("disk full")
		end
	end
	local result = W.dump({ FlushBytes = 100000 }) or {}
	local last = table.concat(W.log, "\n")
	check("a full disk is a failed dump", result.ok == false and has(last, "FAILED: could not write") and has(last, "disk full"), last)
	check("and stops after three writes", attempts <= 5, attempts)

	-- executors that return false, or nil and a reason, and do not throw
	for _, answer in { { false }, { nil, "no space" } } do
		W = newWorld()
		local realWrite = W.env.writefile
		W.env.writefile = function(path, data)
			if path:find("tree.txt", 1, true) then
				return answer[1], answer[2]
			end
			return realWrite(path, data)
		end
		W.dump({})
		local text = W.file("summary.txt")
		check("a write that only returns " .. tostring(answer[1]) .. " counts as failed", has(text, "file not written") and has(text, "tree.txt")
			and has(text, "Status:  FAILED: could not write"), text)
	end

	-- the decompiler is still busy with the first dump when the second one starts
	W = newWorld()
	for i = 1, 8 do
		newInstance("ModuleScript", "Module" .. i, W.service("ReplicatedStorage"))
	end
	local decompile = W.env.decompile
	W.env.decompile = function(inst)
		W.env.task.wait(3)
		return decompile(inst)
	end
	W.disk = function(path)
		if path:find("Module2") or path:find("data/") then
			error("disk full")
		end
	end
	result = W.dump({}) or {}
	W.disk = nil
	local again = W.dump({}) or {}
	check("a dump after a failed one is complete", result.ok == false and again.ok == true and again.errors == 0 and #W.list("scripts") == 8
		and #W.decompiled <= 11, #W.list("scripts") .. " scripts, " .. #W.decompiled .. " calls " .. W.file("summary.txt"))

	W = flatGame(3000)
	result = W.dump({ MaxInstances = 500 }) or {}
	check("MaxInstances is exact and named", result.count == 500 and has(W.file("summary.txt"), "MaxInstances = 500"), result.count)

	W = smallGame()
	W.dump({ MaxDepth = 2 })
	check("MaxDepth is named", has(W.file("summary.txt"), "MaxDepth = 2") and not has(W.file("tree.txt"), "Door1"))

	W = smallGame()
	rawset(W.service("Workspace"):FindFirstChild("Gameplay"), "locked", { Name = true })
	result = W.dump({}) or {}
	check("an unreadable name is named and costs no children", result.errors == 1 and has(W.file("summary.txt"), "unreadable object")
		and has(W.file("tree.txt"), "Door1 [Model]"), W.file("summary.txt"))
	check("the status says it", has(W.file("summary.txt"), "Status:  complete, with 1 kind of problems"))

	W = smallGame()
	W.dump({})
	check("a clean dump is complete", has(W.file("summary.txt"), "Status:  complete\n") and has(W.file("summary.txt"), "Errors: 0"))
end)

--------------------------------------------------------------------------------
-- index of the scripts
--------------------------------------------------------------------------------

local function indexGame()
	local W = newWorld()
	build(W.service("ReplicatedStorage"), {
		{ "Folder", "Net", {}, { { "RemoteEvent", "Buy" }, { "RemoteEvent", "Sold" }, { "RemoteEvent", "Forgotten" }, { "RemoteFunction", "Ask" } } },
		{ "ModuleScript", "Prices" }, { "ModuleScript", "Shop" }, { "ModuleScript", "ShopCopy" }, { "ModuleScript", "Bare" },
	})
	build(W.service("RobloxReplicatedStorage"), { { "RemoteEvent", "SetPlayerBlockList" } })
	W.scriptSource = {
		Shop = table.concat({
			"local ReplicatedStorage = game:GetService(\"ReplicatedStorage\")",
			"local Net = ReplicatedStorage:WaitForChild(\"Net\")",
			"local Prices = require(ReplicatedStorage.Prices)",
			"local Buy = Net:WaitForChild(\"Buy\")",
			"Buy:FireServer(\"Sword\", 5);",
			"Net.Sold.OnClientEvent:Connect(function(p1) end)",
			"local answer = Net.Ask:InvokeServer({",
			"    kind = \"all\",",
			"})",
			"Packets.auras.requestRoll.send(true);",
			"local icon = \"rbxassetid://424242\"",
			"require(script.Parent.Nowhere)",
		}, "\n"),
		Bare = "-- Empty bytecode",
	}
	W.scriptSource.ShopCopy = W.scriptSource.Shop
	return W
end

case("the index of the scripts", function()
	local W = indexGame()
	local result = W.dump({}) or {}
	local shop
	for _, name in W.list("scripts") do
		shop = name:find("_Shop%.lua$") and name or shop
	end
	shop = tostring(shop)
	local remotes = W.file("remotes.txt")
	check("no errors", result.errors == 0, W.file("summary.txt"))
	check("a sent remote", has(remotes, "RemoteEvent\t0\tReplicatedStorage.Net.Buy\n    sent from " .. shop .. ":5  Buy:FireServer(\"Sword\", 5);\n"), remotes)
	check("a heard remote", has(remotes, "ReplicatedStorage.Net.Sold\n    heard in " .. shop .. ":6  Net.Sold.OnClientEvent:Connect("), remotes)
	check("a call over three lines", has(remotes, shop .. ":7  local answer = Net.Ask:InvokeServer({ kind = \"all\", })"), remotes)
	check("an unused remote", has(remotes, "ReplicatedStorage.Net.Forgotten\n    no saved script uses it"))
	check("a message of a packet module", has(remotes, "\nPackets.auras.requestRoll\n    sent from " .. shop .. ":10  "))
	check("Roblox's own remotes come last", (remotes:find("# Roblox's own", 1, true) or 1e9) < (remotes:find("SetPlayerBlockList", 1, true) or 0)
		and (remotes:find("requestRoll", 1, true) or 1e9) < (remotes:find("# Roblox's own", 1, true) or 0))
	local scripts = W.file("scripts.txt")
	check("scripts.txt: lines, requires, path", has(scripts, shop .. "\tModuleScript\t12\t2\t0\tReplicatedStorage.Shop\t"), scripts)
	check("scripts.txt: required by", scripts:find("_Prices%.lua\tModuleScript\t1\t0\t1\t") ~= nil, scripts)
	check("scripts.txt: copies and empty ones", has(scripts, "same text as " .. shop) and has(scripts, "ReplicatedStorage.Bare\tno bytecode"))
	local requires = W.file("requires.txt")
	check("requires.txt", has(requires, "ReplicatedStorage.Shop  (" .. shop .. ")\n    ReplicatedStorage.Prices\n    ? (script.Parent.Nowhere)"), requires)
	check("asset ids of scripts", has(W.file("assets.txt"), "424242\tModuleScript\tsource\t" .. shop .. ":11"), W.file("assets.txt"))

	W = indexGame()
	W.dumper = W.load()
	if W.dumper.Index then
		W.dumper.Index.run = function()
			error("index broke")
		end
	end
	result = W.dump({}) or {}
	check("without an index the plain remotes.txt stays", has(W.file("remotes.txt"), "ReplicatedStorage.Net.Buy") and not has(W.file("remotes.txt"), "sent from")
		and has(W.file("summary.txt"), "index broke") and W.has("scripts.txt"))

	-- odd sources. The patterns of the first version needed minutes for some of them
	local blanks = string.rep(" ", 20000)
	local many = { "local v1 = game.ReplicatedStorage.Net.Buy" }
	for i = 1, 1000 do
		table.insert(many, "local a" .. i .. " = " .. string.rep("x + ", 100) .. "1; v1:FireServer(a" .. i .. ");")
	end
	for name, odd in {
		["20,000 blanks in a call"] = { "local v1 = game.ReplicatedStorage.Net.Buy\nv1:FireServer(" .. blanks .. "x)", ":2  v1:FireServer(" },
		["20,000 blanks behind a name"] = { "local v1 = game.ReplicatedStorage.Net.Buy" .. "\nlocal v2 = f(" .. blanks .. "x)\nv2:FireServer(1)\nv1:FireServer(v2)", ":4  v1:FireServer(v2)" },
		["1,000 calls in one line"] = { table.concat(many, "\n", 1, 2) .. table.concat(many, " ", 3), ":2  v1:FireServer(a1000);" },
	} do
		W = indexGame()
		W.scriptSource.Shop = odd[1]
		local began = os.clock()
		result = W.dump({}) or {}
		remotes = W.file("remotes.txt")
		check(name .. ": found, and not slow", result.errors == 0 and has(remotes, "ReplicatedStorage.Net.Buy\n    sent from " .. shop .. ":") and has(remotes, odd[2])
			and os.clock() - began < 2, os.clock() - began .. " s " .. remotes)
	end
	local frames = {}
	for i, calls in { 1, 500 } do
		W = indexGame()
		W.scriptSource.Shop = table.concat(many, "\n", 1, calls + 1)
		W.dump({ YieldEvery = 1 })
		frames[i] = W.frames
	end
	check("the game gets frames inside one script", frames[2] - frames[1] >= 499, frames[1] .. " and " .. frames[2])
	check("the last value before the call counts", (function()
		W = indexGame()
		W.scriptSource.Shop = "local v1 = game.ReplicatedStorage.Net.Buy\nv1:FireServer(1)\nx.v1 = 3\nv1 = game.ReplicatedStorage.Net.Forgotten\nv1:FireServer(2)"
		W.dump({})
		remotes = W.file("remotes.txt")
		return has(remotes, "Net.Buy\n    sent from " .. shop .. ":2  v1:FireServer(1)\n") and has(remotes, "Net.Forgotten\n    sent from " .. shop .. ":5  v1:FireServer(2)\n")
	end)(), remotes)

	W = indexGame()
	W.dump({ ScriptIndex = false })
	check("ScriptIndex = false", W.has("scripts.txt") and not W.has("requires.txt") and not has(W.file("remotes.txt"), "sent from"))
end)

--------------------------------------------------------------------------------
-- rebuild.lua
--------------------------------------------------------------------------------

case("rebuild.lua", function()
	local W = smallGame()
	W.dump({})
	check("off by default", W.has("summary.txt") and not W.has("rebuild/rebuild.lua"))

	W = smallGame()
	local workspace = W.service("Workspace")
	for i = 1, 2 do
		build(workspace, { { "Model", "Twin", {}, { { "Part", "Child" .. i } } } })
	end
	newInstance("Folder", "Two\nLines", workspace):SetAttribute("Curve", "\0\1" .. "5")
	newInstance("ObjectValue", "Early", workspace, { Value = newInstance("Part", "Later", W.service("ReplicatedStorage")) })
	build(W.me, { { "PlayerGui", "PlayerGui", {}, { { "Folder", "Hud" } } } })
	W.dump({ SaveRebuild = true, FlushBytes = 500 })
	local place, err = rebuildIn(W.file("rebuild/rebuild.lua"))
	check("compiles and runs", place ~= nil, err)
	if place then
		local child1, child2 = place:FindFirstChild("Child1", true), place:FindFirstChild("Child2", true)
		check("equal names keep their own children", child1 and child2 and child1.Parent ~= child2.Parent and child1.Parent.Name == "Twin"
			and child2.Parent.Name == "Twin")
		local odd = place:FindFirstChild("Two\nLines", true)
		check("name with a line break, attribute with a zero byte", odd ~= nil and odd:GetAttributes().Curve == "\0\1" .. "5")
		local early = place:FindFirstChild("Early", true)
		check("a reference to a later object", early ~= nil and early.Value ~= nil and early.Value.Name == "Later")
		check("nothing of the players", place:FindFirstChild("Hud", true) == nil)
	end
end)

--------------------------------------------------------------------------------
-- tools/to_place.luau, run as its own program on files on the disk
--------------------------------------------------------------------------------

-- writes the newest dump to OUT, turns it into a place and reads that back
local OUT = "tests/out"
local function placeOf(W, change)
	if fs.isDir(OUT) then
		fs.removeDir(OUT)
	end
	fs.writeDir(OUT .. "/scripts")
	fs.writeDir(OUT .. "/data")
	for _, name in W.list("scripts") do
		fs.writeFile(OUT .. "/scripts/" .. name, W.file("scripts/" .. name))
	end
	fs.writeFile(OUT .. "/data/nodes.ndjson", change(W.file("data/nodes.ndjson")))
	local result = process.exec(process.env.LUNE or "lune", { "run", "tools/to_place.luau", OUT })
	local place = result.ok and fs.isFile(OUT .. "/place.rbxl") and roblox.deserializePlace(fs.readFile(OUT .. "/place.rbxl")) or nil
	fs.removeDir(OUT)
	return place, result.stdout .. result.stderr
end

case("tools/to_place.luau", function()
	local W = smallGame()
	local workspace, storage = W.service("Workspace"), W.service("ReplicatedStorage")
	for i = 1, 2 do
		local car = newInstance("Model", "Car", workspace)
		car.PrimaryPart = newInstance("Part", "Wheel" .. i, car, { Size = roblox.Vector3.new(i, 2, 3) })
	end
	local spot = newInstance("Folder", "Spot", workspace)
	spot:SetAttribute("Level", 5)
	spot:SetAttribute("Where", roblox.Vector3.new(1, 2, 3))
	spot:AddTag("Zone")
	build(storage, { { "ClassFromTomorrow", "Box", {}, { { "StringValue", "Inside", { Value = "kept" } } } } })
	build(W.me, { { "PlayerGui", "PlayerGui", {}, { { "Folder", "Hud" } } } })
	W.scriptSource.Config = "return { Price = 5 }\n"
	W.dump({})

	for name, change in {
		["a dump of 1.1"] = function(nodes)
			return nodes
		end,
		-- 1.0 wrote no ParentId: the parent is the last object before it at the path one step up
		["a dump of 1.0"] = function(nodes)
			return (nodes:gsub("\"ParentId\":%d+,", ""))
		end,
	} do
		local place, said = placeOf(W, change)
		check(name .. " becomes a place", place ~= nil, said)
		if place then
			local function find(what)
				return place:FindFirstChild(what, true)
			end
			local one, two = find("Wheel1"), find("Wheel2")
			check(name .. ": equal names keep their own children", one.Parent ~= two.Parent and one.Parent.Name == "Car" and #two.Parent:GetChildren() == 1
				and one.Parent.Parent.ClassName == "Workspace")
			check(name .. ": properties and references", two.Size == roblox.Vector3.new(2, 2, 3) and one.Parent.PrimaryPart == one)
			check(name .. ": a script has its source", find("Config").ClassName == "ModuleScript" and find("Config").Source == "return { Price = 5 }\n")
			check(name .. ": attributes and tags", find("Spot"):GetAttribute("Level") == 5 and find("Spot"):GetAttribute("Where") == roblox.Vector3.new(1, 2, 3)
				and find("Spot"):HasTag("Zone"))
			check(name .. ": a class it does not know costs no children", find("Box").ClassName == "Folder" and find("Inside").Value == "kept"
				and has(said, "ClassFromTomorrow 1"), said)
			check(name .. ": nothing of the players", find("Hud") == nil and find("Tester") == nil)
		end
	end
end)

--------------------------------------------------------------------------------
-- small things
--------------------------------------------------------------------------------

case("title and folder", function()
	local W = newWorld()
	rawget(W.service("MarketplaceService"), "own").GetProductInfoAsync = function()
		W.env.task.wait(1e9)
	end
	W.dump({})
	check("the title is waited for 5 seconds at most", W.finished == true and W.now() < 6, W.now())
	check("without a title the folder has the place id", W.root():find("^game dumps/place123456_%d") ~= nil, W.root())

	for title, folder in {
		["[\u{1F384}] Lantern Harbor"] = "Lantern Harbor",
		["Obby (\u{1F525}\u{1F525})"] = "Obby",
		["[UPD 5] Obby"] = "[UPD 5] Obby",
		["\u{41F}\u{440}\u{438}"] = "place123456",
	} do
		W = newWorld({ title = title })
		W.dump({})
		check("folder for " .. title, W.root():match("^game dumps/(.*)_%d%d%d%d%-") == folder, W.root())
	end
end)

case("odds and ends", function()
	local W = smallGame()
	newInstance("", "FilteredSelection", W.game)
	local result = W.dump({ PerNodeFiles = true, WriteRemoteLogger = true }) or {}
	check("an object without a class shows ?", has(W.file("tree.txt"), "FilteredSelection [?] #"))
	local log = table.concat(W.log, "\n")
	check("options that are gone get one line", has(log, "PerNodeFiles no longer exists") and has(log, "WriteRemoteLogger no longer exists"), log)
	check("and the dump goes on", result.count ~= nil and result.count > 20 and #W.list("data") == 2)
	check("no remote-logger.lua", W.has("summary.txt") and not W.has("remote-logger.lua"))
end)

--------------------------------------------------------------------------------

-- in a thread of its own: a test that waits for something that never comes would end the program without a word
local through = false
local lune = require("@lune/task")
lune.spawn(function()
	for _, entry in cases do
		currentCase = entry.name
		print("\n" .. entry.name)
		local ok, err = pcall(entry.fn)
		if not ok then
			check("the test itself runs", false, err)
		end
	end
	through = true
end)
local patience = os.clock() + 300 -- tools/to_place.luau runs as a program of its own
while not through and os.clock() < patience do
	lune.wait(0.1)
end
check("all tests came to an end", through, currentCase)

print(string.format("\n%d passed, %d failed", passed, #failures))
if #failures > 0 then
	print("  " .. table.concat(failures, "\n  "))
	error(#failures .. " FAILED", 0) -- lune has no os.exit; this ends with exit code 1
end
print("ALL PASS")
