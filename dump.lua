-- GAME DUMPER 1.1.0: saves what your client can see of a Roblox game as text files.
-- 1. Join the game.  2. Paste this whole file into your executor.  3. Run it. It starts by itself.
-- When it says Done, open the newest folder in "game dumps", inside the workspace folder of your executor.
-- For your own games, or games you may copy.
--!nocheck

-- The settings. Change a value here, then run the file again.
-- Or run it, and then DumpGame({ DecompileScripts = false }) for one more dump with other settings.
local SETTINGS = {
	DecompileScripts = true, -- save the scripts as readable text
	SaveJSON = true, -- data/nodes.ndjson: every object as one line of JSON, for programs
	SaveRebuild = false, -- rebuild.lua: a script that builds the map again. Large, and not tried in Studio yet
	SnapshotPlayers = false, -- players.txt: the names of the people on the server
	Notify = true, -- a small message in the game when it starts and when it is done
	OutputFolder = "game dumps", -- inside the workspace folder of your executor

	------------------------------------------------------------------------------
	-- rarely needed

	FolderPerDump = true, -- false: write straight into OutputFolder, over the dump before
	SaveTextProps = true, -- data/props.txt: the settings of every object, for people
	AllProperties = true, -- false: only the short list of the versions before 1.1
	ScriptIndex = true, -- who sends which remote, who requires whom
	CollectAssets = true, -- assets.txt

	MaxDepth = 96,
	MaxInstances = 200000,
	MaxStringLength = 16384,
	MaxTableItems = 512,

	-- Most scripts that go through the decompiler at the same time. It starts with one and takes more as long as that is faster.
	-- Measured in Potassium: every script takes one frame, large or small, and 32 at once take one frame too
	DecompileAtOnce = 16,
	-- seconds for one script. After that its bytecode is saved instead
	ScriptTimeout = 20,
	-- Seconds of work before the game gets its next frame. Lower it when the game stutters. Higher was not faster in the benchmark
	WorkPerFrame = 0.05,
	-- a number: also give the game a frame after that many objects
	YieldEvery = false,
	-- the big files are written in pieces of this many bytes
	FlushBytes = 1048576,

	-- Services that are left out, by class or name. CorePackages is Roblox's own library: in a measured dump
	-- its scripts had no bytecode and cost 0.4 s each in the decompiler, 99 % of a 20 minute dump.
	-- Take one back in with DumpGame({ SkipServices = { CorePackages = false } })
	SkipServices = {
		CoreGui = true,
		CorePackages = true,
		Chat = true,
		Stats = true,
	},
	SkipClasses = {}, -- { Decal = true } leaves out every Decal and what is inside it
	SkipProps = {}, -- { Archivable = true } leaves out that property

	Log = print, -- false: say nothing in the console
}

--------------------------------------------------------------------------------
-- from here on there is nothing to change
--------------------------------------------------------------------------------

local VER = "1.1.0"

-- the settings of this one dump, made from SETTINGS and the options of DumpGame()
local CONFIG = table.clone(SETTINGS)

--------------------------------------------------------------------------------
-- the executor
--------------------------------------------------------------------------------

-- executor globals are resolved through the module environment first so that
-- hosts without a shared global table (test harnesses, some loaders) work.
local MODENV = (function()
	local candidate = nil
	if type(getgenv) == "function" then
		local ok, env = pcall(getgenv)
		if ok and type(env) == "table" then
			if env.writefile ~= nil or env.game ~= nil then
				return env
			end
			candidate = env
		end
	end
	local ls = rawget(_G, "loadstring")
	if type(ls) ~= "function" then
		ls = loadstring
	end
	if type(ls) == "function" then
		local okC, chunk = pcall(ls, "return getfenv")
		if okC and type(chunk) == "function" then
			local okFn, fn = pcall(chunk)
			if okFn and type(fn) == "function" then
				local okEnv, env = pcall(fn, 1)
				if okEnv and type(env) == "table" then
					return env
				end
			end
		end
	end
	return candidate or _G
end)()

-- a function of the executor, nil when it does not have it
local function gfn(name)
	local fn = MODENV[name]
	if type(fn) ~= "function" then
		fn = rawget(_G, name)
	end
	return type(fn) == "function" and fn or nil
end

-- "[dump] 14:05:12  Done in 17 s."
local function log(text)
	if not CONFIG.Log then
		return
	end
	local line = "[dump] " .. os.date("%H:%M:%S") .. "  " .. text
	local console = gfn("rconsoleprint")
	if console then
		pcall(console, line .. "\n")
	end
	pcall(CONFIG.Log, line)
end

-- Roblox's own small message at the edge of the screen. It is an extra: when it fails, nothing else does
local function notify(text, seconds)
	if CONFIG.Notify then
		pcall(function()
			game:GetService("StarterGui"):SetCore("SendNotification", { Title = "Game Dumper  " .. os.date("%H:%M:%S"), Text = text, Duration = seconds })
		end)
	end
end

-- a table that every script in the executor sees, also a second paste of this file
local function sharedTable()
	local ok, env = pcall(getgenv or error)
	return ok and type(env) == "table" and env or _G
end

--------------------------------------------------------------------------------
-- text
--------------------------------------------------------------------------------

local function byteTable(known, format)
	return setmetatable(known, {
		__index = function(self, char)
			local text = string.format(format, char:byte())
			self[char] = text
			return text
		end,
	})
end

-- always three digits: "\1" in front of a "5" would read back as "\15"
local LUAU_BYTE = byteTable({ ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }, "\\%03d")
local JSON_BYTE = byteTable({ ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t", ["\""] = "\\\"", ["\\"] = "\\\\" }, "\\u%04x")

-- One line that every text editor can show: control characters become \n, \t or \000, and so do bytes that are no
-- valid UTF-8. Emoji and other alphabets stay as they are.
local function visible(str)
	if not str:find("[%c\128-\255]") then
		return str
	end
	str = str:gsub("%c", LUAU_BYTE)
	if not utf8.len(str) then
		str = str:gsub("[\128-\255]", LUAU_BYTE)
	end
	return str
end

-- a string as Luau source
local function esc(str)
	if str:find("[\"\\]") then
		str = str:gsub("[\"\\]", "\\%0")
	end
	return "\"" .. visible(str) .. "\""
end

-- a string as JSON
local function jsonText(str)
	if str:find("[\128-\255]") and not utf8.len(str) then
		str = visible(str)
	end
	if str:find("[%c\"\\]") then
		str = str:gsub("[%c\"\\]", JSON_BYTE)
	end
	return "\"" .. str .. "\""
end

-- tostring gives the shortest text that reads back as the same number
local function num(n)
	if n ~= n then
		return "(0/0)"
	elseif n == math.huge then
		return "math.huge"
	elseif n == -math.huge then
		return "(-math.huge)"
	end
	return tostring(n)
end

-- never cuts a character in half
local function cut(str, limit)
	if #str <= limit then
		return str, false
	end
	return (str:sub(1, limit):gsub("[\192-\255][\128-\191]*$", "")), true
end

local function sortedKeys(tbl)
	local keys = {}
	for key in pairs(tbl) do
		keys[#keys + 1] = key
	end
	pcall(table.sort, keys)
	return keys
end

-- a name for a file or folder
local function sanitize(name, fallback, limit)
	name = name:gsub("[\\/:*?\"<>|%c]", "_")
	-- ASCII only: Potassium mangles other bytes in paths, and writing into a folder named
	-- after an emoji game title crashed the client
	local dropped
	name, dropped = name:gsub("[\128-\255]", "")
	if dropped > 0 then
		name = name:gsub("%[%s*%]", ""):gsub("%(%s*%)", "") -- the brackets around an emoji
	end
	name = name:sub(1, limit):gsub("^%s+", ""):gsub("%s+$", "")
	if name == "" or name == "." or name == ".." then
		return fallback
	end
	return name
end

-- 69391 -> "69,391"
local function comma(n)
	local text = string.format("%d", n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (text:gsub("^,", ""))
end

-- 46.4 -> "46 s", 155.2 -> "2 min 35 s"
local function duration(seconds)
	seconds = math.max(1, math.floor(seconds + 0.5))
	return seconds < 100 and seconds .. " s" or math.floor(seconds / 60) .. " min " .. seconds % 60 .. " s"
end

--------------------------------------------------------------------------------
-- options
--------------------------------------------------------------------------------

local Options = {
	-- what each setting takes
	kinds = {
		OutputFolder = "folder", YieldEvery = "number or false", Log = "function",
		SkipServices = "list", SkipClasses = "list", SkipProps = "list",
	},
	-- options that older versions had
	gone = {
		PerNodeFiles = "data/nodes.ndjson has one line per object",
		MaxRebuildProps = "rebuild.lua has no limit any more",
		WriteRemoteLogger = "remotes.txt shows which script sends or hears a remote",
	},
}
for _, name in ipairs({
	"DecompileScripts", "SaveJSON", "SaveRebuild", "SnapshotPlayers", "Notify", "FolderPerDump", "SaveTextProps", "AllProperties",
	"ScriptIndex", "CollectAssets",
}) do
	Options.kinds[name] = "switch"
end
for _, name in ipairs({
	"MaxDepth", "MaxInstances", "MaxStringLength", "MaxTableItems", "DecompileAtOnce", "ScriptTimeout", "WorkPerFrame", "FlushBytes",
}) do
	Options.kinds[name] = "number"
end

-- nil when the value fits, else what the option needs
function Options.needs(name, value)
	local kind, given = Options.kinds[name], type(value)
	if kind == "switch" then
		return given ~= "boolean" and "true or false" or nil
	elseif kind == "list" then
		return given ~= "table" and "curly brackets, for example " .. name .. " = { Something = true }" or nil
	elseif kind == "folder" then
		-- other letters are not safe in Potassium, see sanitize
		local fits = given == "string" and value:find("%w") and not value:find("[^\32-\126]")
		return not fits and "a name in quotes with plain letters, for example \"game dumps\"" or nil
	elseif kind == "function" then
		return given ~= "function" and value ~= false and "a function such as print, or false" or nil
	elseif value == false and kind == "number or false" then
		return nil
	end
	if given == "number" and value > 0 then
		return nil
	end
	local example = type(SETTINGS[name]) == "number" and SETTINGS[name] or 500
	return "a number above 0, for example " .. name .. " = " .. example
end

-- how many letters have to change to make b out of a
function Options.distance(a, b)
	local row = {}
	for j = 0, #b do
		row[j] = j
	end
	for i = 1, #a do
		local diagonal = row[0]
		row[0] = i
		for j = 1, #b do
			local above = row[j]
			row[j] = math.min(above + 1, row[j - 1] + 1, diagonal + (a:byte(i) == b:byte(j) and 0 or 1))
			diagonal = above
		end
	end
	return row[#b]
end

-- the option somebody probably meant, or nil
function Options.nearest(given)
	given = given:lower()
	local best, score = nil, math.max(2, #given // 3) + 1
	for _, name in ipairs(sortedKeys(Options.kinds)) do
		local known = name:lower()
		local distance = Options.distance(given, known)
		if #given >= 4 and known:find(given, 1, true) then -- "Decompile"
			distance = math.min(distance, 2)
		end
		-- "Decompile" fits two of them: the one to switch on and off is meant more often
		if distance < score or (best and distance == score and Options.kinds[best] ~= "switch" and Options.kinds[name] == "switch") then
			best, score = name, distance
		end
	end
	return best
end

-- Every dump starts from SETTINGS, so an option of one dump is gone in the next one.
-- Returns the settings, or nil and a sentence that says what to change
function Options.check(given)
	if given ~= nil and type(given) ~= "table" then
		return nil, "Options go in curly brackets, like this: DumpGame({ DecompileScripts = false })."
	end
	local settings = {}
	for name, value in pairs(SETTINGS) do
		settings[name] = type(value) == "table" and table.clone(value) or value
	end
	for _, name in ipairs(sortedKeys(given or {})) do
		local value = given[name]
		if Options.gone[name] then
			log(name .. " no longer exists and is ignored: " .. Options.gone[name])
		elseif type(value) == "table" and type(settings[name]) == "table" then
			for key, on in pairs(value) do
				if type(key) == "number" then -- { "Decal" } means { Decal = true }
					key, on = on, true
				end
				settings[name][key] = on
			end
		else
			settings[name] = value
		end
	end
	for _, name in ipairs(sortedKeys(settings)) do
		if not Options.kinds[name] then
			local meant = Options.nearest(tostring(name))
			return nil, "There is no option called " .. tostring(name) .. "." .. (meant and " Did you mean " .. meant .. "?" or "")
		end
	end
	-- over all names, because "DecompileScripts = flase" at the top of the file leaves nothing at all
	for _, name in ipairs(sortedKeys(Options.kinds)) do
		local needed = Options.needs(name, settings[name])
		if needed then
			return nil, name .. " needs " .. needed .. "."
		end
	end
	settings.OutputFolder = settings.OutputFolder:gsub("\\", "/"):gsub("^/+", ""):gsub("/+$", "")
	return settings
end

--------------------------------------------------------------------------------
-- this run
--------------------------------------------------------------------------------

local State

local function newState()
	-- the last one is the global of Roblox itself: getgenv() of some executors holds only their own functions
	local lib = MODENV.task or _G.task or task or {}
	return {
		root = CONFIG.OutputFolder .. "/",
		title = nil,
		startedAt = os.clock(),
		phase = "start", -- the step we are in
		readStart = os.clock(), -- when the slow part began, for the time that is left
		percent = 0,
		lock = nil, -- see Lock
		skipped = {}, -- names of the services that were left out
		times = {}, -- step -> seconds
		finished = false,
		canSave = false, -- the first test file could be written
		stop = nil, -- why the dump had to give up
		problems = {}, -- list of { kind, count, examples }, also by kind
		errors = 0,

		-- One entry per object, the index is its id. Parents always come before their children.
		insts = {},
		names = {},
		classes = {},
		parents = {},
		depths = {},
		count = 0,
		-- object -> id. Strong on purpose: a weak table can lose an object while the dump still needs its id
		ids = {},
		byClass = {},
		interesting = {}, -- ids for interesting/ and remotes.txt
		scriptIds = {},
		read = 0, -- objects whose values are saved

		remotes = {},
		assets = {},
		assetCount = 0, -- different ids
		truncated = 0,
		classInfo = {},
		propsFrom = {}, -- source of the property names -> number of classes
		scripts = nil, -- see Scripts
		rebuild = nil, -- see Rebuild

		-- files
		folders = {},
		opened = {}, -- files that exist already
		pending = {}, -- file -> pieces that are not written yet
		failedInRow = 0,
		flushedAt = os.clock(),

		-- pauses
		wait = lib.wait or function() end,
		canWait = lib.wait ~= nil,
		spawn = lib.spawn,
		frameStart = os.clock(),
		steps = 0,
		busy = 0, -- seconds of work of the main thread, without the pauses
		longest = 0,
	}
end

-- Everything that went wrong ends up here, so summary.txt can say it. Three examples per kind are kept.
local function problem(kind, where, detail)
	local entry = State.problems[kind]
	if not entry then
		entry = { kind = kind, count = 0, examples = {} }
		State.problems[kind] = entry
		table.insert(State.problems, entry)
	end
	entry.count += 1
	State.errors += 1
	if #entry.examples < 3 then
		table.insert(entry.examples, visible(where .. (detail ~= nil and " (" .. tostring(detail) .. ")" or "")))
	end
end

-- names from the service down to the object
local function namesTo(id)
	local names = {}
	while id > 0 do
		table.insert(names, 1, State.names[id])
		id = State.parents[id]
	end
	return names
end

local function pathText(id)
	return visible(table.concat(namesTo(id), "."))
end

--------------------------------------------------------------------------------
-- files
--------------------------------------------------------------------------------

local function folderExists(path)
	local isfolder = gfn("isfolder")
	local ok, answer = pcall(isfolder or error, path)
	return ok and answer == true
end

-- makes every folder of the path. Errors do not matter here: if a folder is missing, the first write says so
local function makeFolders(path)
	local soFar = ""
	for segment in path:gsub("\\", "/"):gmatch("[^/]+") do
		soFar ..= (soFar == "" and "" or "/") .. segment
		if not folderExists(soFar) then
			pcall(gfn("makefolder"), soFar)
		end
	end
end

local function onDisk(operation, file, data)
	if State.stop then
		return false
	end
	local folder = file:match("^(.*)/")
	if folder and not State.folders[folder] then
		State.folders[folder] = true
		makeFolders(State.root .. folder)
	end
	local ok, result, why = pcall(gfn(operation), State.root .. file, data)
	-- some executors do not throw, they return false, or nil and the reason
	if ok and result ~= false and (result ~= nil or why == nil) then
		State.opened[file] = true
		State.failedInRow = 0
		return true
	end
	local err = why or result
	problem("file not written", file, err)
	State.failedInRow += 1
	if State.failedInRow == 3 then
		State.stop = "could not write to " .. State.root .. " three times in a row (" .. tostring(err) .. "). Is the disk full?"
	end
	return false
end

local function writeFile(file, data)
	return onDisk("writefile", file, data)
end

-- the first piece goes through writefile: Potassium's appendfile does not create a missing file
local function appendFile(file, data)
	return onDisk(State.opened[file] and "appendfile" or "writefile", file, data)
end

local function flush(file, waiting)
	-- after a failed write the text stays and is tried again with the next piece
	if waiting.bytes > 0 and appendFile(file, table.concat(waiting.parts)) then
		table.clear(waiting.parts)
		waiting.bytes = 0
	end
end

local function flushAll()
	for file, waiting in pairs(State.pending) do
		flush(file, waiting)
	end
end

-- for files that grow with every object: written in pieces of FlushBytes, and every 5 seconds
local function buffered(file, text)
	local waiting = State.pending[file]
	if not waiting then
		waiting = { parts = {}, bytes = 0 }
		State.pending[file] = waiting
	end
	waiting.parts[#waiting.parts + 1] = text
	waiting.bytes += #text
	if waiting.bytes >= CONFIG.FlushBytes then
		flush(file, waiting)
	end
end

--------------------------------------------------------------------------------
-- one dump at a time
--------------------------------------------------------------------------------

-- Two dumps at once would slow each other down and the game twice. The mark sits in a table that all scripts of the
-- executor share, so it also stops a second paste of this file.
local Lock = { NAME = "GameDumperRunning" }

-- the dump that is running now, else nil. One that gave no sign for 60 seconds is dead
function Lock.other()
	local lock = sharedTable()[Lock.NAME]
	if type(lock) == "table" and type(lock.beat) == "number" and math.abs(os.clock() - lock.beat) < 60 then
		return lock
	end
	return nil
end

function Lock.take()
	local lock = { beat = os.clock(), percent = 0 }
	sharedTable()[Lock.NAME] = lock
	return lock
end

function Lock.free(lock)
	local shared = sharedTable()
	if shared[Lock.NAME] == lock then
		shared[Lock.NAME] = nil
	end
end

--------------------------------------------------------------------------------
-- how far it is
--------------------------------------------------------------------------------

local Progress = {}

-- Seconds until the dump is done, nil while nobody can know. The objects are read first and take most of every frame, so the
-- scripts get faster when that is over. Counting both at the speed so far said "45 seconds" in a dump of 23.
function Progress.secondsLeft()
	local now = os.clock()
	local elapsed = now - State.readStart
	if elapsed < 2 or State.read == 0 then
		return nil
	end
	local reading = elapsed / State.read * (State.count - State.read)
	local queue = State.scripts
	if not queue or queue.done >= #queue.jobs then
		return reading + Progress.LISTS
	elseif queue.costOf == 0 then
		return nil
	end
	local perWork = queue.cost / queue.costOf
	if queue.waits then -- a script that waits for frames takes one at least, also when the objects are done
		perWork = math.max(perWork, queue.frameTime / queue.allowed)
	end
	if State.phase == "scripts" and queue.freeTime > 1 and queue.freeWork > 0 then
		perWork = queue.freeTime / queue.freeWork -- the real speed of the last seconds
	end
	-- what the scripts still get done while the objects are read
	local beside = reading * queue.workDone / elapsed
	return reading + math.max(0, queue.work - queue.workDone - beside) * perWork + Progress.LISTS
end

Progress.LISTS = 0.6 -- seconds for the lists at the end, measured in three live dumps

function Progress.leftText(seconds)
	if not seconds then
		return "working out the time"
	elseif seconds < 2.5 then
		return "almost done"
	elseif seconds < 20 then
		return "about " .. math.floor(seconds + 0.5) .. " seconds left"
	elseif seconds < 87.5 then
		return "about " .. math.floor(seconds / 5 + 0.5) * 5 .. " seconds left"
	end
	local tens = math.floor(seconds / 10 + 0.5)
	local minutes, rest = tens // 6, tens % 6 * 10
	return "about " .. minutes .. (minutes == 1 and " minute" or " minutes") .. (rest > 0 and " " .. rest .. " seconds" or "") .. " left"
end

-- "17 %  Workspace  about 25 seconds left"
function Progress.line()
	local phase = State.phase
	if phase == "start" then
		return "Still waiting."
	elseif phase == "list" then
		return "Listing the objects, " .. comma(State.count) .. " so far."
	end
	local where, left = "writing the lists", 0
	if phase == "read" or phase == "scripts" then
		left = Progress.secondsLeft()
		if phase == "scripts" then
			where = string.format("scripts, %d of %d", State.scripts.done, #State.scripts.jobs)
		else
			local id = math.max(State.read, 1)
			while State.parents[id] > 0 do
				id = State.parents[id]
			end
			where = visible(State.names[id])
		end
	end
	local elapsed = os.clock() - State.startedAt
	local percent = left and math.floor(100 * elapsed / (elapsed + left)) or math.floor(100 * State.read / State.count)
	State.percent = math.clamp(percent, State.percent, 99) -- never backwards
	return State.percent .. " %  " .. where .. "  " .. Progress.leftText(left)
end

--------------------------------------------------------------------------------
-- pauses
--------------------------------------------------------------------------------

local Scripts = {}

-- Gives the game a frame. Every wait of the main thread goes through here
local function nextFrame()
	local mine = State
	mine.wait()
	local now, running = os.clock(), sharedTable()[Lock.NAME]
	if State ~= mine or (type(running) == "table" and running ~= mine.lock) then
		coroutine.yield() -- we were away for a minute and a newer dump has taken over: this one ends here
	end
	State.frameStart = now
	State.lock.beat = now
	Scripts.check()
	if now - State.flushedAt > 5 then
		flushAll() -- if the game closes now, at most 5 seconds are lost
		State.flushedAt = now
		local ok, line = pcall(Progress.line)
		if ok then
			log(line)
		end
		State.lock.percent = State.percent
	end
end

-- Called in every long loop. Lets the game have a frame when WorkPerFrame seconds are used up
local function pause()
	State.steps += 1
	local worked = os.clock() - State.frameStart
	if worked < CONFIG.WorkPerFrame and not (CONFIG.YieldEvery and State.steps % CONFIG.YieldEvery == 0) then
		return
	end
	State.longest = math.max(State.longest, worked)
	State.busy += worked
	nextFrame()
end

--------------------------------------------------------------------------------
-- a value as Luau source
--------------------------------------------------------------------------------

local Types = {}

function Types.Instance(v)
	local id = State.ids[v]
	return id and "resolve(" .. id .. ")" or "nil"
end

function Types.CFrame(v)
	local x, y, z, a, b, c, d, e, f, g, h, i = v:GetComponents()
	return "CFrame.new(" .. num(x) .. ", " .. num(y) .. ", " .. num(z) .. ", " .. num(a) .. ", " .. num(b) .. ", " .. num(c)
		.. ", " .. num(d) .. ", " .. num(e) .. ", " .. num(f) .. ", " .. num(g) .. ", " .. num(h) .. ", " .. num(i) .. ")"
end

function Types.Vector3(v)
	return "Vector3.new(" .. num(v.X) .. ", " .. num(v.Y) .. ", " .. num(v.Z) .. ")"
end

function Types.Vector2(v)
	return "Vector2.new(" .. num(v.X) .. ", " .. num(v.Y) .. ")"
end

function Types.Vector3int16(v)
	return "Vector3int16.new(" .. num(v.X) .. ", " .. num(v.Y) .. ", " .. num(v.Z) .. ")"
end

function Types.Vector2int16(v)
	return "Vector2int16.new(" .. num(v.X) .. ", " .. num(v.Y) .. ")"
end

-- a colour channel as Roblox stores it (32 bit) -> 0 to 255
local CHANNEL = {}
for k = 0, 255 do
	CHANNEL[(string.unpack("<f", string.pack("<f", k / 255)))] = k
end

function Types.Color3(v)
	local r, g, b = CHANNEL[v.R], CHANNEL[v.G], CHANNEL[v.B]
	if r and g and b then
		return "Color3.fromRGB(" .. r .. ", " .. g .. ", " .. b .. ")"
	end
	return "Color3.new(" .. num(v.R) .. ", " .. num(v.G) .. ", " .. num(v.B) .. ")"
end

function Types.BrickColor(v)
	return "BrickColor.new(" .. num(v.Number) .. ")"
end

function Types.UDim(v)
	return "UDim.new(" .. num(v.Scale) .. ", " .. num(v.Offset) .. ")"
end

function Types.UDim2(v)
	local x, y = v.X, v.Y
	return "UDim2.new(" .. num(x.Scale) .. ", " .. num(x.Offset) .. ", " .. num(y.Scale) .. ", " .. num(y.Offset) .. ")"
end

function Types.Rect(v)
	return "Rect.new(" .. num(v.Min.X) .. ", " .. num(v.Min.Y) .. ", " .. num(v.Max.X) .. ", " .. num(v.Max.Y) .. ")"
end

function Types.NumberRange(v)
	return "NumberRange.new(" .. num(v.Min) .. ", " .. num(v.Max) .. ")"
end

function Types.NumberSequence(v)
	local points = {}
	for i, point in ipairs(v.Keypoints) do
		points[i] = "NumberSequenceKeypoint.new(" .. num(point.Time) .. ", " .. num(point.Value) .. ")"
	end
	return "NumberSequence.new({" .. table.concat(points, ", ") .. "})"
end

function Types.ColorSequence(v)
	local points = {}
	for i, point in ipairs(v.Keypoints) do
		points[i] = "ColorSequenceKeypoint.new(" .. num(point.Time) .. ", " .. Types.Color3(point.Value) .. ")"
	end
	return "ColorSequence.new({" .. table.concat(points, ", ") .. "})"
end

function Types.Ray(v)
	return "Ray.new(" .. Types.Vector3(v.Origin) .. ", " .. Types.Vector3(v.Direction) .. ")"
end

function Types.Region3(v)
	local middle, half = v.CFrame.Position, v.Size / 2
	return "Region3.new(" .. Types.Vector3(middle - half) .. ", " .. Types.Vector3(middle + half) .. ")"
end

local enumText = {} -- an EnumItem is the same object every time
function Types.EnumItem(v)
	local text = enumText[v]
	if not text then
		text = "Enum." .. tostring(v.EnumType) .. "." .. v.Name
		enumText[v] = text
	end
	return text
end

function Types.TweenInfo(v)
	return "TweenInfo.new(" .. num(v.Time) .. ", " .. Types.EnumItem(v.EasingStyle) .. ", " .. Types.EnumItem(v.EasingDirection)
		.. ", " .. num(v.RepeatCount) .. ", " .. tostring(v.Reverses) .. ", " .. num(v.DelayTime) .. ")"
end

function Types.Font(v)
	return "Font.new(" .. esc(v.Family) .. ", " .. Types.EnumItem(v.Weight) .. ", " .. Types.EnumItem(v.Style) .. ")"
end

function Types.PathWaypoint(v)
	return "PathWaypoint.new(" .. Types.Vector3(v.Position) .. ", " .. Types.EnumItem(v.Action) .. ", " .. esc(v.Label) .. ")"
end

function Types.PhysicalProperties(v)
	return "PhysicalProperties.new(" .. num(v.Density) .. ", " .. num(v.Friction) .. ", " .. num(v.Elasticity) .. ", "
		.. num(v.FrictionWeight) .. ", " .. num(v.ElasticityWeight) .. ")"
end

-- Axes and Faces: the names of the sides that are switched on
local function sides(v, enum)
	local on = {}
	for _, item in ipairs(enum:GetEnumItems()) do
		if v[item.Name] then
			on[#on + 1] = Types.EnumItem(item)
		end
	end
	return table.concat(on, ", ")
end

function Types.Axes(v)
	return "Axes.new(" .. sides(v, Enum.Axis) .. ")"
end

function Types.Faces(v)
	return "Faces.new(" .. sides(v, Enum.NormalId) .. ")"
end

function Types.DateTime(v)
	return "DateTime.fromUnixTimestampMillis(" .. num(v.UnixTimestampMillis) .. ")"
end

function Types.Content(v)
	return type(v.Uri) == "string" and "Content.fromUri(" .. esc(v.Uri) .. ")" or "Content.none"
end

local function toText(v, depth, seen)
	local kind = typeof(v)
	if kind == "string" then
		local short, wasCut = cut(v, CONFIG.MaxStringLength)
		if wasCut then
			State.truncated += 1
		end
		return esc(short)
	elseif kind == "number" then
		return num(v)
	elseif kind == "boolean" or kind == "nil" then
		return tostring(v)
	elseif kind == "table" then
		depth, seen = depth or 0, seen or {}
		if depth >= 6 or seen[v] then
			return "{}"
		end
		seen[v] = true
		local out = {}
		for n, key in ipairs(sortedKeys(v)) do
			if n > CONFIG.MaxTableItems then
				out[n] = "--[[truncated]]"
				break
			end
			out[n] = "[" .. toText(key, depth + 1, seen) .. "] = " .. toText(v[key], depth + 1, seen)
		end
		seen[v] = nil
		return "{" .. table.concat(out, ", ") .. "}"
	end
	if Types[kind] then
		return Types[kind](v)
	end
	return esc(tostring(v)) -- a type this version does not know
end

local function safeText(value, where)
	local ok, text = pcall(toText, value)
	if ok then
		return text
	end
	problem("value not readable", where, text)
	return "nil --[[ not readable ]]"
end

--------------------------------------------------------------------------------
-- which properties a class has
--------------------------------------------------------------------------------

-- Properties.list, at the end of this file: "Class:Superclass:Property,Property" per line
local Properties = {}

-- Every object is asked for these, and they are always written. It is the whole list of the versions before 1.1.
local ALWAYS = {}
for name in string.gmatch([[
	Name Archivable Size Position CFrame Color Material BrickColor Transparency Anchored CanCollide CanTouch CanQuery Shape
	Text TextColor3 TextSize Font BackgroundColor3 BackgroundTransparency Visible Image ImageColor3 ImageTransparency
	ScrollingDirection ScaleType Value Enabled SoundId Volume Looped Playing MeshId TextureID Texture AnimationId Frame Offset
	Emissive LightEmission AlphaMode DoubleSided MaxDistance Ambient Brightness ClockTime FogColor FogEnd FogStart Gravity
	CameraType FieldOfView CurrentCamera WalkSpeed JumpPower Health MaxHealth DisplayName UserId Team TeamColor Character
	LightInfluence CastShadow Reflectance Massless
]], "%w+") do
	ALWAYS[name] = true
end

local NEVER = { Parent = true, ClassName = true, RobloxLocked = true, DataCost = true, Sandboxed = true }

-- properties that hold the address of a picture, sound, mesh or animation
local ASSET_PROPS = {}
for name in string.gmatch([[
	Image HoverImage PressedImage TopImage MidImage BottomImage FallbackImage RewardImage MouseIcon CursorIcon ActivatedCursorIcon Icon
	Texture TextureID TextureId BaseTextureId OverlayTextureId SunTextureId MoonTextureId SkyboxBk SkyboxDn SkyboxFt SkyboxLf SkyboxRt
	SkyboxUp ColorMap NormalMap MetalnessMap RoughnessMap Graphic ShirtTemplate PantsTemplate Thumbnail
	SoundId AssetId MeshId CageMeshId ReferenceMeshId AnimationId Video LinkedSource
]], "%w+") do
	ASSET_PROPS[name] = true
end

local function readOne(inst, name)
	return inst[name]
end

-- name -> true when it is surely a property of the class, false when it may be a child with that name
function Properties.candidates(inst, class)
	local names = {}
	for name in pairs(ALWAYS) do
		names[name] = false
	end
	if not CONFIG.AllProperties then
		return names, "the short list"
	end
	local above, inList = class, false
	while above:find("^[%w_]+$") do
		local own
		above, own = Properties.list:match("\n" .. above .. ":([%w_]*):([^\n]*)")
		if not own then
			break
		end
		inList = true
		for name in own:gmatch("[^,]+") do
			names[name] = true
		end
	end
	if inList then
		return names, "built-in list"
	end
	-- A class newer than the list. Executors return a list of names, or name -> value
	local ask = gfn("getproperties") or gfn("getPropertyList")
	local ok, answer = pcall(ask or error, inst)
	local found = false
	for key, value in pairs(ok and type(answer) == "table" and answer or {}) do
		local name = type(key) == "string" and key or value
		if type(name) == "string" and not names[name] then
			names[name] = false
			found = true
		end
	end
	return names, found and "getproperties" or "the short list"
end

local function isChild(inst, name, value)
	return typeof(value) == "Instance" and value.Parent == inst and value.Name == name
end

-- What to read from the objects of a class. Found out once, on the first object: a read that fails is an exception
-- and costs about 8 us, one that works far less. The old versions tried 66 names on every object and 57 failed,
-- which was most of the time of a dump.
-- "X is not a valid member of Y" counts for the whole class. Any other error may be the fault of this one object, so
-- the name stays when the list knows it or when a new object of the class has it.
function Properties.of(inst, class)
	local info = State.classInfo[class]
	if info then
		return info
	end
	local candidates, source = Properties.candidates(inst, class)
	local made, fresh = pcall(function()
		return Instance.new(class)
	end)

	info = { names = {}, props = {}, worked = false } -- worked: one object gave all of them
	local readable = 0
	for _, name in ipairs(sortedKeys(candidates)) do
		local ok, value, keep = false, nil, false
		if not NEVER[name] and not CONFIG.SkipProps[name] then
			ok, value = pcall(readOne, inst, name)
			if ok then
				readable += 1
				-- inst.Value finds a child called Value too, and that is no property
				keep = candidates[name] or not isChild(inst, name, value)
			elseif not tostring(value):find("is not a valid member", 1, true) then
				keep = candidates[name] or (made and pcall(readOne, fresh, name))
			end
		end
		if keep then
			local prop = {
				name = name,
				always = ALWAYS[name] or false,
				default = nil,
				text = name .. " = ",
				json = jsonText(name) .. ":\"",
				rebuild = esc(name) .. ", ",
				asset = ASSET_PROPS[name] or false,
				failed = 0,
				worked = ok, -- at least one object gave it
			}
			if not prop.always then
				-- only worth writing when it differs from a new object of the class
				local hasDefault, default = made, nil
				if made then
					hasDefault, default = pcall(readOne, fresh, name)
				end
				prop.always, prop.default = not hasDefault, default
			end
			table.insert(info.names, name)
			table.insert(info.props, prop)
		end
	end
	if made then
		pcall(function()
			fresh:Destroy()
		end)
	end
	if readable == 0 then
		error("none of its properties can be read", 0) -- the next object of the class may be better
	end
	State.classInfo[class] = info
	State.propsFrom[source] = (State.propsFrom[source] or 0) + 1
	return info
end

local function readAll(inst, names, values)
	for i = 1, #names do
		values[i] = inst[names[i]]
	end
end

-- values[i] belongs to info.props[i]. One pcall for the whole list; one by one only when that fails
function Properties.read(inst, info, values)
	table.clear(values)
	if pcall(readAll, inst, info.names, values) then
		info.worked = true
		return
	end
	table.clear(values)
	local failed, why = {}, {}
	for i, name in ipairs(info.names) do
		local ok, value = pcall(readOne, inst, name)
		if ok then
			values[i] = value
			info.props[i].worked = true
		else
			table.insert(failed, i)
			table.insert(why, value)
		end
	end
	local id = State.ids[inst]
	if #failed > #info.names / 2 then -- this object is locked, the class is fine
		problem("unreadable object", pathText(id), why[1])
		return
	end
	for k = #failed, 1, -1 do
		local i = failed[k]
		local prop = info.props[i]
		prop.failed += 1
		if prop.name ~= "Name" then -- the list of objects has named that one already
			problem("property not readable", pathText(id) .. "." .. prop.name, why[k])
		end
		-- three objects refused it and none ever gave it: do not pay for the exception on every further object
		if prop.failed >= 3 and not (prop.worked or info.worked) then
			problem("property given up", State.classes[id] .. "." .. prop.name, "three objects refused it, the others were not asked")
			table.remove(info.names, i)
			table.remove(info.props, i)
			table.move(values, i + 1, #info.names + 1, i)
		end
	end
end

--------------------------------------------------------------------------------
-- pass 1: list every object
--------------------------------------------------------------------------------

-- the order of the Explorer in Studio, then the rest
local SERVICE_ORDER = {
	"Workspace", "Players", "Lighting", "MaterialService", "ReplicatedFirst", "ReplicatedStorage", "StarterGui",
	"StarterPack", "StarterPlayer", "Teams", "SoundService", "TextChatService",
}

local SCRIPT_CLASS = { Script = true, LocalScript = true, ModuleScript = true }

-- the event the client listens to, per class. getconnections wants this signal,
-- not the Instance; RemoteFunction has no event and stays "-" in remotes.txt
local CLIENT_EVENT = {
	RemoteEvent = "OnClientEvent",
	UnreliableRemoteEvent = "OnClientEvent",
	BindableEvent = "Event",
	ProximityPrompt = "Triggered",
	ClickDetector = "MouseClick",
}

-- classes that get a list in interesting/
local INTERESTING = setmetatable({}, {
	__index = function(self, class)
		local answer = CLIENT_EVENT[class] ~= nil or class:find("RemoteFunction$") ~= nil or class:find("Gui$") ~= nil
			or class:find("GuiObject$") ~= nil
		self[class] = answer
		return answer
	end,
})

local function identify(inst)
	return inst.Name, inst.ClassName
end

local function childrenOf(inst)
	return inst:GetChildren()
end

local function servicesInOrder()
	local rank = {}
	for i, class in ipairs(SERVICE_ORDER) do
		rank[class] = i
	end
	local services = childrenOf(game)
	local place = {}
	for i, service in ipairs(services) do
		local ok, _, class = pcall(identify, service)
		place[service] = ok and rank[class] or 100 + i
	end
	table.sort(services, function(a, b)
		return place[a] < place[b]
	end)
	return services
end

local function isSkipped(name, class, depth)
	if CONFIG.SkipClasses[class] then
		return true
	end
	-- the class too: a game can rename its services
	return depth == 1 and (CONFIG.SkipServices[class] or CONFIG.SkipServices[name]) or false
end

local function addObject(inst, name, class, parent, depth)
	local id = State.count + 1
	State.count = id
	State.ids[inst] = id
	State.insts[id], State.names[id], State.classes[id] = inst, name, class
	State.parents[id], State.depths[id] = parent, depth
	State.byClass[class] = (State.byClass[class] or 0) + 1
	if INTERESTING[class] then
		table.insert(State.interesting, id)
	end
	if SCRIPT_CLASS[class] and CONFIG.DecompileScripts then
		table.insert(State.scriptIds, id)
	end
	return id
end

-- Gives every object its id, so a value may point to an object further down. Writes tree.txt on the way
local function listObjects()
	local stack, parentOf, depthOf, top = {}, {}, {}, 0
	local function push(children, parent, depth)
		for i = #children, 1, -1 do
			top += 1
			stack[top], parentOf[top], depthOf[top] = children[i], parent, depth
		end
	end

	buffered("tree.txt", "Game: " .. visible(State.title) .. "\nPlaceId: " .. tostring(game.PlaceId) .. "\n\n")
	push(servicesInOrder(), 0, 1)
	while top > 0 and not State.stop do
		local inst, parent, depth = stack[top], parentOf[top], depthOf[top]
		stack[top] = nil
		top -= 1
		if not State.ids[inst] then -- moved while we were listing: it has its place already
			local ok, name, class = pcall(identify, inst)
			if not ok then
				local why = name
				local okClass, onlyClass = pcall(readOne, inst, "ClassName")
				name, class = "?", okClass and onlyClass or "?"
				problem("unreadable object", (parent > 0 and pathText(parent) .. "." or "") .. "? [" .. class .. "]", why)
			end
			class = class ~= "" and class or "?"
			local line = string.rep("  ", depth - 1) .. visible(name) .. " [" .. class .. "]"
			if isSkipped(name, class, depth) then
				buffered("tree.txt", line .. " (skipped)\n")
				if depth == 1 then
					table.insert(State.skipped, visible(name))
				end
			elseif State.count >= CONFIG.MaxInstances then
				problem("limit reached", "MaxInstances = " .. CONFIG.MaxInstances, "the objects after it were not saved")
				break
			else
				local id = addObject(inst, name, class, parent, depth)
				buffered("tree.txt", line .. " #" .. id .. "\n")
				local okKids, children = pcall(childrenOf, inst)
				if not okKids then
					problem("unreadable object", pathText(id), children)
				elseif #children > 0 and depth >= CONFIG.MaxDepth then
					problem("limit reached", pathText(id), "MaxDepth = " .. CONFIG.MaxDepth .. ", its children were not saved")
				else
					push(children, id, depth + 1)
				end
			end
		end
		pause()
	end
	log("Found " .. comma(State.count) .. " objects" .. (CONFIG.DecompileScripts and " and " .. comma(#State.scriptIds) .. " scripts" or "") .. ".")
end

--------------------------------------------------------------------------------
-- remotes and the other interesting objects
--------------------------------------------------------------------------------

local ROBLOX_OWN = { RobloxReplicatedStorage = true, CoreGui = true, CorePackages = true }

local function noteRemote(id)
	local inst, class = State.insts[id], State.classes[id]
	local entry = { id = id, class = class, receivers = {} }
	entry.isRemote = class:find("RemoteEvent$") ~= nil or class:find("RemoteFunction$") ~= nil
	entry.isRobloxOwn = ROBLOX_OWN[namesTo(id)[1]] or false
	local event, getconnections = CLIENT_EVENT[class], gfn("getconnections")
	if event and getconnections then
		local ok, connections = pcall(function()
			return getconnections(inst[event])
		end)
		if ok and type(connections) == "table" then
			entry.connections = #connections
			for _, connection in ipairs(connections) do
				local okFn, fn = pcall(function()
					return connection.Function or connection.func
				end)
				if okFn and type(fn) == "function" then
					local okInfo, info = pcall(debug.info, fn, "s")
					table.insert(entry.receivers, visible(tostring(okInfo and info or fn)))
				end
			end
		end
	end
	table.insert(State.remotes, entry)
end

-- Without an index: class, connections, path. With one: also the script lines that use the remote
local function writeRemotes(index)
	local own, robloxOwn = {}, {}
	for _, entry in ipairs(State.remotes) do
		local lines = entry.isRobloxOwn and robloxOwn or own
		table.insert(lines, entry.class .. "\t" .. tostring(entry.connections or "-") .. "\t" .. pathText(entry.id))
		for _, receiver in ipairs(entry.receivers) do
			table.insert(lines, "    <- " .. receiver)
		end
		if index and entry.isRemote then
			local uses = index.uses[entry.id]
			if uses then
				table.move(uses, 1, #uses, #lines + 1, lines)
			elseif not entry.isRobloxOwn then
				table.insert(lines, "    no saved script uses it")
			end
		end
	end
	local all = { "# class\tconnections\tpath" }
	table.move(own, 1, #own, 2, all)
	if index and next(index.unknown) then
		table.insert(all, "\n# messages of a packet module, and calls whose remote is only known while the game runs")
		for _, name in ipairs(sortedKeys(index.unknown)) do
			local uses = index.unknown[name]
			table.insert(all, visible(name))
			table.move(uses, 1, #uses, #all + 1, all)
		end
	end
	if #robloxOwn > 0 then
		table.insert(all, "\n# Roblox's own, in every game")
		table.move(robloxOwn, 1, #robloxOwn, #all + 1, all)
	end
	writeFile("remotes.txt", table.concat(all, "\n"))
end

local function writeInteresting()
	for _, id in ipairs(State.interesting) do
		local class = State.classes[id]
		buffered("interesting/" .. sanitize(class, "class", 40) .. ".txt", pathText(id) .. "\t" .. class .. "\n")
		if CLIENT_EVENT[class] or class:find("Remote", 1, true) then
			noteRemote(id)
		end
		pause()
	end
end

--------------------------------------------------------------------------------
-- scripts, decompiled beside pass 2
--------------------------------------------------------------------------------

local EMPTY = "-- Empty bytecode"

-- Saves what came out for one script. text = nil: nothing did
local function settle(job, text, kind, why)
	local queue = State.scripts
	if job.done or job.queue ~= queue then
		return -- or it belongs to a dump that was stopped
	end
	job.done, job.text, job.kind = true, text, kind
	queue.done += 1
	queue.workDone += job.work
	queue.lastDone = os.clock()
	if text then
		job.file = job.name .. "." .. kind
		job.empty = kind == "lua" and text:find("^%-%- Empty bytecode") ~= nil
		writeFile("scripts/" .. job.file, text)
	else
		problem("script without source", pathText(job.id), why)
	end
	-- the copies that came while the decompiler was busy with this one
	for _, copy in ipairs(job.waiting or {}) do
		settle(copy, text, kind, why)
	end
end

local function readBytecode(inst)
	local ok, code = pcall(State.scripts.getBytecode or error, inst)
	return ok and type(code) == "string" and code ~= "" and code or nil
end

-- "Script" for one that runs on the server, so the client has no code of it. One with RunContext = Client is a
-- LocalScript in all but name
local function scriptKind(job)
	local class = State.classes[job.id]
	if class == "Script" then
		local ok, context = pcall(readOne, State.insts[job.id], "RunContext")
		return ok and tostring(context):find("Client") and "LocalScript" or class
	end
	return class
end

-- Is it sure that a script without bytecode is empty? Only when getscriptbytecode has shown in this dump that it works
-- for scripts of this kind (for server scripts: that it works at all), and when the decompiler has said the same three
-- times and never anything else. An executor may have a getscriptbytecode that gives nothing, or not for every kind.
local function surelyEmpty(kind)
	local queue = State.scripts
	local works = queue.gaveCode[kind] or (kind == "Script" and next(queue.gaveCode) ~= nil)
	return works and (not queue.decompiler or (queue.noCode[kind] or 0) >= 3)
end

-- the readable source, else nil and the reason
local function askDecompiler(inst)
	local queue = State.scripts
	if not queue.decompiler or queue.givenUp then
		return nil, "the decompiler was not asked"
	end
	local ok, text = pcall(queue.decompiler, inst)
	if ok and type(text) == "string" and text ~= "" then
		return text
	end
	return nil, ok and "the decompiler returned nothing" or text
end

-- The answer came after ScriptTimeout and the dump still runs: the readable text goes beside the bytecode. The decompiler
-- is slow then, not dead, so it does not count as a script that was lost
local function settleLate(job, text)
	local queue = State.scripts
	if job.queue ~= queue or State.finished then
		return
	end
	queue.timeouts, queue.lost, queue.givenUp = 0, queue.lost - 1, false
	for _, one in ipairs({ job, table.unpack(job.waiting) }) do
		one.text, one.kind, one.file = text, "lua", one.name .. ".lua"
		one.empty = text:find("^%-%- Empty bytecode") ~= nil
		writeFile("scripts/" .. one.file, text)
	end
end

local function runJob(job)
	local queue, inst = State.scripts, State.insts[job.id]
	local kind = scriptKind(job)
	if not job.looked then
		job.code = readBytecode(inst)
	end
	local code = job.code
	if code then
		queue.gaveCode[kind] = true
	elseif surelyEmpty(kind) then
		return settle(job, EMPTY, "lua") -- the decompiler may take 0.4 s to say the same
	end
	-- the same bytecode (a script copied into 40 models) is decompiled once
	local first = code and queue.byCode[code]
	if first and first ~= job then -- itself: this is its second try
		queue.copies += 1
		table.insert(first.waiting, job)
		if first.done then
			settle(job, first.text, first.kind)
		end
		return
	end
	job.waiting = job.waiting or {}
	if code then
		queue.byCode[code] = job
	end

	local busy, frame = State.busy, queue.frames
	local text, why = askDecompiler(inst)
	local back = os.clock()
	if State.scripts ~= queue then
		return -- this dump was stopped, and another one runs now
	end
	-- what this script would have taken without the work of the main thread, shared by all that ran at the same time.
	-- Old scripts count less and less, so the number follows the game
	local cost = math.max(back - job.startedAt - (State.busy - busy), 0.001)
	queue.cost = queue.cost * 0.98 + cost / math.max(queue.workers, 1)
	queue.costOf = queue.costOf * 0.98 + job.work
	job.since = queue.waits and back or job.startedAt
	Scripts.judge(text ~= nil, math.max(1, queue.frames - frame))
	if job.lost then -- took longer than ScriptTimeout, Scripts.check has saved the bytecode
		if text then
			settleLate(job, text)
		end
		return
	end
	if text then
		queue.timeouts = 0
	elseif job.beside and queue.decompiler and not queue.givenUp and not job.second then
		job.second = true
		table.insert(queue.again, job)
		return
	end
	if text and not code then -- an error is no answer
		queue.noCode[kind] = text:find("^%-%- Empty bytecode") and (queue.noCode[kind] or 0) + 1 or -math.huge
	end
	if text then
		return settle(job, text, "lua")
	elseif code then
		if queue.decompiler and not queue.givenUp then
			problem("script not decompiled, bytecode saved", pathText(job.id), why)
		end
		return settle(job, code, "luac")
	end
	local ok, source = pcall(readOne, inst, "Source")
	if ok and type(source) == "string" and source ~= "" then
		return settle(job, source, "lua")
	end
	settle(job, nil, nil, why)
end

-- Is it faster with more scripts at once? Only for a decompiler that waits for frames: then the game goes on while it works.
-- Twice as many after a few good answers, back to the last number when each script takes that many more frames. One at a time for
-- the rest of the dump when it fails for many
function Scripts.judge(good, frames)
	local queue = State.scripts
	if not good then
		queue.levelBad += 1
		if queue.levelBad >= 3 and queue.levelBad * 4 > queue.levelCount then
			queue.allowed, queue.growAt = 1, math.huge
		end
		return
	end
	queue.levelFrames += frames
	queue.levelCount += 1
	if not queue.waits or queue.levelCount < queue.allowed * 4 or queue.done < queue.growAt then
		return
	end
	local mean = queue.levelFrames / queue.levelCount
	if queue.level and mean > queue.level * 1.7 and queue.allowed > 1 then
		queue.allowed = queue.allowed // 2
		queue.level, queue.growAt = nil, queue.done + 60
	elseif queue.allowed < CONFIG.DecompileAtOnce then
		queue.level = mean
		queue.allowed = math.min(queue.allowed * 2, CONFIG.DecompileAtOnce)
	end
	queue.levelFrames, queue.levelCount, queue.levelBad = 0, 0, 0
end

-- the next script. Those that failed beside others get a second try at the end, alone
local function nextJob()
	local queue = State.scripts
	if queue.taken < #queue.jobs then
		queue.taken += 1
		return queue.jobs[queue.taken]
	end
	return queue.workers == 1 and table.remove(queue.again) or nil
end

local function worker()
	local queue = State.scripts
	while queue == State.scripts and not State.stop and queue.workers <= queue.allowed do
		local job = nextJob()
		if not job then
			break
		end
		job.startedAt = os.clock()
		job.since = job.startedAt
		job.beside = queue.workers > 1 -- another script is in the decompiler at the same time
		queue.running[job] = true
		local ok, err = pcall(runJob, job)
		queue.running[job] = nil
		if job.lost then
			return -- Scripts.check has started another worker
		elseif not ok then
			settle(job, nil, nil, err)
		end
		-- all workers together must not freeze the game, with a decompiler that does not wait for frames or with large files
		queue.held += os.clock() - job.since
		if queue.held > CONFIG.WorkPerFrame then
			State.longest = math.max(State.longest, queue.held)
			queue.held = 0
			State.wait()
		end
	end
	queue.workers -= 1
end

local function addWorker()
	local queue = State.scripts
	queue.workers += 1
	for job in pairs(queue.running) do
		job.beside = queue.workers > 1
	end
	State.spawn(worker)
end

-- Looks at the bytecode of every script first (0.03 ms each in Potassium). A script that is there twice is decompiled once, and
-- in many games a third of them are copies that stand at the end: without knowing that, the time left is far too long
local function lookAhead(queue)
	local seen, began, gave = {}, os.clock(), false
	for _, job in ipairs(queue.jobs) do
		job.work = 1
		if queue.getBytecode and os.clock() - began < 2 then
			local code = readBytecode(State.insts[job.id])
			job.code, job.looked = code, true
			if code then
				gave = true
				job.work = seen[code] and 0.02 or 1 + #code / 100000
				seen[code] = true
			end
		end
		pause()
	end
	-- how long a frame of this game takes when it is left alone
	local before = os.clock()
	for _ = 1, 3 do
		State.wait()
	end
	State.frameStart = os.clock()
	queue.frameTime = (State.frameStart - before) / 3
	for _, job in ipairs(queue.jobs) do
		if gave and job.looked and not job.code then
			job.work = 0.02 -- nothing to decompile
		end
		queue.work += job.work
	end
end

function Scripts.start()
	local jobs = {}
	for i, id in ipairs(State.scriptIds) do
		jobs[i] = { id = id, name = id .. "_" .. sanitize(State.names[id], State.classes[id] .. "_" .. id, 48) }
	end
	State.scripts = {
		jobs = jobs,
		taken = 0,
		done = 0,
		running = {},
		byCode = {}, -- bytecode -> the first job that has it
		copies = 0,
		gaveCode = {}, -- kind of script -> true when getscriptbytecode gave something for one
		noCode = {}, -- kind of script -> how often the decompiler agreed that there is no code
		timeouts = 0, -- in a row
		lost = 0, -- timeouts in all
		givenUp = false, -- the decompiler is not asked any more
		lastDone = os.clock(),
		decompiler = gfn("decompile") or gfn("decompile_script"),
		getBytecode = gfn("getscriptbytecode"),
		ready = false,

		-- several at once
		workers = 0,
		allowed = 1, -- workers there may be now
		waits = false, -- the decompiler gives the game its frames
		held = 0, -- seconds the workers kept the game waiting
		frames = 0,
		level = nil, -- frames for one script with half as many workers
		levelFrames = 0,
		levelCount = 0,
		levelBad = 0,
		again = {}, -- scripts for a second try
		growAt = 0,

		-- the time that is left. One piece of work is about one small script
		work = 0,
		workDone = 0,
		cost = 0, -- seconds
		costOf = 0, -- for so much work
		freeTime = 0, -- the same after all objects are read, from the clock
		freeWork = 0,
		frameTime = 1 / 60,
		freeAt = nil,
		freeDone = 0,
	}
	for _, job in ipairs(jobs) do
		job.queue = State.scripts
	end
	if not State.scripts.decompiler and #jobs > 0 then
		problem("no decompiler", "this executor has no decompile function", "scripts are saved as bytecode")
	end
	if #jobs > 0 then
		lookAhead(State.scripts)
	end
	State.scripts.lastDone = os.clock()
	State.scripts.ready = true
	if State.spawn then
		addWorker()
	end
end

-- Runs after every pause: a script that hangs the decompiler must not hang the dump
function Scripts.check()
	local queue, now = State.scripts, os.clock()
	if not queue or not queue.ready or not State.spawn or queue.done == #queue.jobs then
		return
	end
	queue.held = 0
	queue.frames += 1
	-- a worker that is inside the decompiler while we are here: the decompiler waits
	queue.waits = queue.waits or next(queue.running) ~= nil
	for _ = queue.workers + 1, State.stop and 0 or math.min(queue.allowed, queue.workers + #queue.jobs - queue.taken) do
		addWorker()
	end
	if State.phase == "scripts" then
		if queue.freeAt then
			local keep = math.exp((queue.freeAt - now) / 6) -- the last seconds count most
			queue.freeTime = queue.freeTime * keep + now - queue.freeAt
			queue.freeWork = queue.freeWork * keep + queue.workDone - queue.freeDone
		end
		queue.freeAt, queue.freeDone = now, queue.workDone
	end
	local lost = {}
	for job in pairs(queue.running) do
		if now - job.startedAt > CONFIG.ScriptTimeout then
			table.insert(lost, job)
		end
	end
	for _, job in ipairs(lost) do
		job.lost = true
		queue.running[job] = nil
		queue.timeouts += 1
		queue.lost += 1
		queue.allowed, queue.growAt = 1, math.huge
		queue.givenUp = queue.givenUp or queue.timeouts >= 3 or queue.lost >= 10
		problem("script took too long", pathText(job.id), "more than " .. CONFIG.ScriptTimeout .. " s, its bytecode was saved")
		settle(job, job.code, "luac", "it has no bytecode either")
		State.spawn(worker)
	end
	-- the worker thread itself was thrown away
	if next(queue.running) == nil and now - queue.lastDone > CONFIG.ScriptTimeout then
		queue.lastDone = now
		queue.workers = 0
		addWorker()
	end
end

-- waits for the scripts that are left after pass 2
function Scripts.finish()
	local queue = State.scripts
	if not State.spawn then
		queue.workers = 1
		worker()
	end
	while queue.done < #queue.jobs and not State.stop do
		nextFrame()
	end
	queue.byCode = {}
end

--------------------------------------------------------------------------------
-- rebuild.lua, only with SaveRebuild = true
--------------------------------------------------------------------------------

local Rebuild = {}

-- services a place file can hold; Players and Roblox's own services are left out
Rebuild.ROOTS = {
	Workspace = true, Lighting = true, ReplicatedStorage = true, ReplicatedFirst = true, StarterGui = true, StarterPlayer = true,
	StarterPack = true, SoundService = true, Teams = true, MaterialService = true, TextChatService = true,
}

Rebuild.HEADER = [==[
--!nocheck
-- Made by Game Dumper. Builds the dumped objects again when it runs in an empty place in Studio.
-- Objects are found by their id and never by name, so equal names are safe. Scripts come without their source.

local I = {} -- id in the dump -> object
local made, missing = 0, 0

local function resolve(id)
	return I[id]
end

local function service(id, class)
	local ok, found = pcall(game.GetService, game, class)
	I[id] = ok and found or nil
end

local ENGINE_MADE = { Terrain = true, StarterPlayerScripts = true, StarterCharacterScripts = true }

local function new(id, class, parentId)
	local ok, inst
	if ENGINE_MADE[class] then
		ok, inst = true, I[parentId] and I[parentId]:FindFirstChildOfClass(class)
	else
		ok, inst = pcall(Instance.new, class)
	end
	if ok and inst then
		I[id] = inst
		made += 1
	else
		missing += 1
	end
end

local function set(inst, prop, value)
	if inst then
		pcall(function()
			inst[prop] = value
		end)
	end
end

local function setattr(inst, name, value)
	if inst then
		pcall(function()
			inst:SetAttribute(name, value)
		end)
	end
end

local function tag(inst, name)
	if inst then
		pcall(function()
			inst:AddTag(name)
		end)
	end
end

local function parent(id, parentId)
	if I[parentId] then
		set(I[id], "Parent", I[parentId])
	end
end

--[[ structure ]]
]==]

Rebuild.FOOTER = [==[

print(("rebuilt %d objects, %d could not be made"):format(made, missing))
]==]

-- text that has to wait for its place at the end of the file, kept in pieces of 1 MB
local function collector()
	return { parts = {}, bytes = 0, pieces = {} }
end

local function collect(into, text)
	into.parts[#into.parts + 1] = text
	into.bytes += #text
	if into.bytes >= CONFIG.FlushBytes then
		table.insert(into.pieces, table.concat(into.parts))
		table.clear(into.parts)
		into.bytes = 0
	end
end

function Rebuild.start()
	State.rebuild = { active = false, values = collector(), parents = collector() }
	buffered("rebuild/rebuild.lua", Rebuild.HEADER)
end

-- called for every object, parents first. The structure goes straight to disk
function Rebuild.object(id, class, parentId)
	if parentId == 0 then
		State.rebuild.active = Rebuild.ROOTS[class] or false
	end
	if not State.rebuild.active then
		return
	elseif parentId == 0 then
		buffered("rebuild/rebuild.lua", "service(" .. id .. ", " .. esc(class) .. ")\n")
	else
		buffered("rebuild/rebuild.lua", "new(" .. id .. ", " .. esc(class) .. ", " .. parentId .. ")\n")
		collect(State.rebuild.parents, "parent(" .. id .. ", " .. parentId .. ")\n")
	end
end

function Rebuild.finish()
	flush("rebuild/rebuild.lua", State.pending["rebuild/rebuild.lua"])
	for _, part in ipairs({
		{ title = "values", from = State.rebuild.values },
		{ title = "parents", from = State.rebuild.parents },
	}) do
		appendFile("rebuild/rebuild.lua", "\n--[[ " .. part.title .. " ]]\n")
		for _, piece in ipairs(part.from.pieces) do
			appendFile("rebuild/rebuild.lua", piece)
			pause()
		end
		appendFile("rebuild/rebuild.lua", table.concat(part.from.parts))
	end
	appendFile("rebuild/rebuild.lua", Rebuild.FOOTER)
end

--------------------------------------------------------------------------------
-- pass 2: save the values
--------------------------------------------------------------------------------

local function noteAsset(id, prop, value)
	if type(value) ~= "string" then
		if typeof(value) ~= "Content" then
			return
		end
		value = tostring(value.Uri)
	end
	local asset = value:match("rbxassetid://(%d+)") or value:match("rbxassetid%?id=(%d+)")
		or value:match("rbxasset://[%w%p]+") or value:match("^(https?://.+)$")
	if asset then
		table.insert(State.assets, visible(asset) .. "\t" .. State.classes[id] .. "\t" .. prop .. "\t" .. pathText(id))
	end
end

local function attributesOf(inst)
	return inst:GetAttributes()
end

local function tagsOf(inst)
	return inst:GetTags()
end

local function readTags(inst)
	local ok, tags = pcall(tagsOf, inst)
	if not ok then
		ok, tags = pcall(gfn("gettags") or error, inst)
	end
	return ok and type(tags) == "table" and tags or {}
end

-- what JSON can hold as it is; everything else goes into AttributeValues as text
local function isPlain(value)
	local kind = type(value)
	return kind == "boolean" or (kind == "string" and utf8.len(value) ~= nil)
		or (kind == "number" and value == value and math.abs(value) ~= math.huge)
end

-- used again for every object
local values = {}
local lines, json, sets = {}, {}, {}
local pathAt, jsonPathAt = {}, {} -- depth -> path of the object we are in

local function saveObject(id)
	local inst, name, class = State.insts[id], State.names[id], State.classes[id]
	local depth, parentId = State.depths[id], State.parents[id]
	local path = pathAt[depth]
	table.clear(lines)
	table.clear(json)
	table.clear(sets)

	-- properties. Each kept value is written up to three times: readable, as JSON, for rebuild.lua
	local okRead, why = pcall(function()
		local info = Properties.of(inst, class)
		Properties.read(inst, info, values)
		for i, prop in ipairs(info.props) do
			local value = values[i]
			if value ~= nil and (prop.always or value ~= prop.default) then
				local text = safeText(value, path .. "." .. prop.name)
				lines[#lines + 1] = prop.text .. text
				json[#json + 1] = prop.json .. (text:find("[\"\\]") and text:gsub("[\"\\]", "\\%0") or text) .. "\""
				if State.rebuild then
					sets[#sets + 1] = "set(I[" .. id .. "], " .. prop.rebuild .. text .. ")\n"
				end
				if prop.asset and CONFIG.CollectAssets then
					noteAsset(id, prop.name, value)
				end
			end
		end
	end)
	if not okRead then
		problem("unreadable object", path, why)
	end

	-- attributes and tags
	local plain, other = {}, {}
	local okAttrs, attributes = pcall(attributesOf, inst)
	if not okAttrs then
		problem("record without attributes", path, attributes)
		attributes = {}
	end
	if next(attributes) then
		for _, key in ipairs(sortedKeys(attributes)) do
			local value = attributes[key]
			local text = safeText(value, path .. " attribute " .. key)
			lines[#lines + 1] = "Attribute " .. visible(key) .. " = " .. text
			if isPlain(value) then
				plain[#plain + 1] = jsonText(key) .. ":" .. (type(value) == "string" and jsonText(value) or tostring(value))
			else
				other[#other + 1] = jsonText(key) .. ":" .. jsonText(text)
			end
			if State.rebuild then
				sets[#sets + 1] = "setattr(I[" .. id .. "], " .. esc(key) .. ", " .. text .. ")\n"
			end
		end
	end
	local tags = readTags(inst)
	for i, tagName in ipairs(tags) do
		lines[#lines + 1] = "Tag " .. visible(tagName)
		if State.rebuild then
			sets[#sets + 1] = "tag(I[" .. id .. "], " .. esc(tagName) .. ")\n"
		end
		tags[i] = jsonText(tagName)
	end

	if CONFIG.SaveTextProps then
		lines[#lines + 1] = ""
		buffered("data/props.txt", "\n== " .. id .. " " .. path .. " (" .. class .. ")\n" .. table.concat(lines, "\n"))
	end
	if CONFIG.SaveJSON then
		buffered("data/nodes.ndjson", "{\"Id\":" .. id .. ",\"ParentId\":" .. parentId .. ",\"Name\":" .. jsonText(name)
			.. ",\"ClassName\":" .. jsonText(class) .. ",\"Path\":[" .. jsonPathAt[depth] .. "]"
			.. ",\"Attributes\":{" .. table.concat(plain, ",") .. "}"
			.. (#other > 0 and ",\"AttributeValues\":{" .. table.concat(other, ",") .. "}" or "")
			.. (#tags > 0 and ",\"Tags\":[" .. table.concat(tags, ",") .. "]" or "")
			.. ",\"Props\":{" .. table.concat(json, ",") .. "}}\n")
	end
	if State.rebuild then
		Rebuild.object(id, class, parentId)
		if State.rebuild.active then
			collect(State.rebuild.values, "-- " .. path .. " (" .. class .. ")\n" .. table.concat(sets))
		end
	end
end

local function saveObjects()
	for id = 1, State.count do
		if State.stop then
			return
		end
		-- parents come first, so the path of the parent is always at depth - 1
		local depth, name = State.depths[id], State.names[id]
		if depth == 1 then
			pathAt[1], jsonPathAt[1] = visible(name), jsonText(name)
		else
			pathAt[depth] = pathAt[depth - 1] .. "." .. visible(name)
			jsonPathAt[depth] = jsonPathAt[depth - 1] .. "," .. jsonText(name)
		end
		local ok, err = pcall(saveObject, id)
		if not ok then
			problem("unreadable object", pathAt[depth], err)
		end
		State.read = id
		pause()
	end
end

--------------------------------------------------------------------------------
-- index of the scripts: who requires whom, where each remote is sent or heard
--------------------------------------------------------------------------------

-- Reads the decompiled sources as plain text. The decompiler always writes "name = value" and one call per line,
-- so a remote can be followed from ":FireServer(" back to its WaitForChild("Name").
local Index = {}

-- text, direction, true for packet modules (ByteNet and alike)
Index.CALLS = {
	{ ":FireServer(", "sent from" },
	{ ":InvokeServer(", "sent from" },
	{ ".OnClientEvent", "heard in" },
	{ ".OnClientInvoke", "heard in" },
	{ ".send(", "sent from", true },
	{ ".invoke(", "sent from", true },
	{ ".listen(", "heard in", true },
}

-- Real code has short lines. Some scripts hold a whole program or a table of data in one line, and the patterns below
-- would work on that for seconds. So only this many characters before and after a call are looked at
Index.NEAR = 2000

-- the same as text:match("^%s*(.-)%s*$"), which takes minutes for a very long run of blanks
local function trim(text)
	local from, to = text:find("%S"), #text
	if not from then
		return ""
	end
	while text:find("^%s", to) do
		to -= 1
	end
	return text:sub(from, to)
end

-- every "name = " of a source: name -> list of positions
local function assignments(source)
	local all = {}
	local at = source:find(" = ", 1, true)
	while at do
		local from = at
		while from > 1 and source:find("^[%w_]", from - 1) do
			from -= 1
		end
		if from < at and source:sub(from - 1, from - 1) ~= "." then
			local name = source:sub(from, at - 1)
			all[name] = all[name] or {}
			table.insert(all[name], from)
		end
		at = source:find(" = ", at + 1, true)
	end
	return all
end

-- what stands behind the last "name = " before pos, else behind the first one after it
local function assignment(script, name, pos)
	script.assigned = script.assigned or assignments(script.source)
	local places = script.assigned[name]
	if not places then
		return nil
	end
	local low, high = 1, #places
	while low < high do
		local middle = math.ceil((low + high) / 2)
		if places[middle] <= pos then
			low = middle
		else
			high = middle - 1
		end
	end
	local source, from = script.source, places[low] + #name + 3
	return source:sub(from, math.min((source:find("\n", from, true) or #source + 1) - 1, from + Index.NEAR)), places[low]
end

-- require takes texts too: "./Economy", "../Net", "@self/Net", "@game/ReplicatedStorage/Net"
local function stringPath(text, own)
	local path = table.clone(own)
	if text:sub(1, 6) == "@self/" then
		text = text:sub(7)
	elseif text:sub(1, 6) == "@game/" then
		path, text = {}, text:sub(7)
	elseif text:sub(1, 1) == "." then
		table.remove(path)
	else
		return nil
	end
	for segment in text:gmatch("[^/]+") do
		if segment == ".." then
			table.remove(path)
		elseif segment ~= "." then
			table.insert(path, segment)
		end
	end
	return path
end

-- ReplicatedStorage.Packages:WaitForChild("X") -> { "ReplicatedStorage", "Packages", "X" }
-- nil when a part of it is only known while the game runs
local function expressionPath(expr, script, pos, depth)
	if depth > 6 or #expr > Index.NEAR then
		return nil
	end
	expr = trim(expr)
	if expr:sub(-1) == ";" then
		expr = trim(expr:sub(1, -2))
	end
	while expr:match("^%b()$") do
		expr = expr:sub(2, -2)
	end
	local text = expr:match('^"([^"]*)"$')
	if text then
		return stringPath(text, script.path)
	end
	local base, rest = expr:match("^([%a_][%w_]*)(.*)$")
	local path
	if not base then
		return nil
	elseif base == "script" then
		path = table.clone(script.path)
	elseif base == "game" then
		path = {}
	elseif base == "workspace" then
		path = { "Workspace" }
	else
		local value, at = assignment(script, base, pos)
		path = value and expressionPath(value, script, at - 1, depth + 1)
		if not path then
			return nil
		end
	end
	while rest ~= "" do
		local name, after = rest:match("^%.([%a_][%w_]*)(.*)$")
		if name == "Parent" then
			table.remove(path)
		elseif name then
			table.insert(path, name)
		else
			local method
			method, name, after = rest:match('^:(%a+)%("([^"]*)"[^%)]*%)(.*)$')
			if not method then
				name, after = rest:match('^%["([^"]*)"%](.*)$')
			elseif not (method == "WaitForChild" or method == "GetService" or method:find("^FindFirst")) then
				return nil
			end
			if not name then
				return nil
			end
			table.insert(path, name)
		end
		rest = after
	end
	return path
end

-- the expression that ends right before position at of a line
local function receiver(line, at)
	local i = at - 1
	while i > 0 do
		local char = line:sub(i, i)
		if char == ")" or char == "]" then
			local open, depth = char == ")" and "(" or "[", 0
			repeat
				local other = line:sub(i, i)
				depth += other == char and 1 or other == open and -1 or 0
				i -= 1
			until depth == 0 or i == 0
		elseif char:find("[%w_%.:]") then
			i -= 1
		else
			break
		end
	end
	return line:sub(i + 1, at - 1)
end

-- The line of a call, from position from on. Arguments that go on over more lines ("send({") are put on one line
local function wholeCall(source, line, from, at, call)
	local text = trim(line)
	if call[2] == "sent from" and text:sub(-1) ~= ";" then
		local open = at + #call[1] - 1
		local arguments = source:sub(open, open + Index.NEAR):match("^%b()")
		if arguments then
			text = source:sub(from, open - 1):match("^%s*(.*)$") .. arguments:gsub("%s+", " ")
		end
	end
	local short, wasCut = cut(text, 200)
	return visible(short) .. (wasCut and " ..." or "")
end

local function each(source, needle, fn)
	local at = source:find(needle, 1, true)
	while at do
		fn(at)
		at = source:find(needle, at + #needle, true)
	end
end

-- a function that finds the id behind a path like { "ReplicatedStorage", "Net", "Buy" }
function Index.finder()
	local child = {} -- "<parent id>/<name>" -> id of the first child with that name
	for id = 1, State.count do
		local key = State.parents[id] .. "/" .. State.names[id]
		child[key] = child[key] or id
		if State.depths[id] == 1 then
			key = "0/" .. State.classes[id]
			child[key] = child[key] or id
		end
		pause()
	end
	local me = game:GetService("Players").LocalPlayer
	if me and child["0/Players"] then
		child[child["0/Players"] .. "/LocalPlayer"] = State.ids[me]
	end
	return function(path)
		local id = 0
		for _, name in ipairs(path) do
			id = child[id .. "/" .. name]
			if not id then
				return nil
			end
		end
		return id > 0 and id or nil
	end
end

-- the places in one source that matter, in the order of the text: { position, call or "require" or "asset" }
function Index.places(source)
	local places = {}
	each(source, "require(", function(at)
		if not source:sub(at - 1, at - 1):find("[%w_]") then
			table.insert(places, { at + 7, "require" })
		end
	end)
	each(source, "rbxassetid://", function(at)
		table.insert(places, { at + 13, "asset" })
	end)
	for _, call in ipairs(Index.CALLS) do
		each(source, call[1], function(at)
			table.insert(places, { at, call })
		end)
	end
	table.sort(places, function(a, b)
		return a[1] < b[1]
	end)
	return places
end

function Index.run()
	local index = {
		requires = {}, -- list of { from = job, to = id or nil, text }
		requiresOf = {}, -- job -> number
		requiredBy = {}, -- id -> number
		uses = {}, -- id of a remote -> lines for remotes.txt
		unknown = {}, -- the same for calls whose remote was not found, by expression
		assets = {}, -- lines for assets.txt
	}
	local find = Index.finder()
	local remotesNamed = {}
	for _, entry in ipairs(State.remotes) do
		if entry.isRemote then
			local name = State.names[entry.id]
			remotesNamed[name] = remotesNamed[name] or {}
			table.insert(remotesNamed[name], entry.id)
		end
	end
	local isRemote = {}
	for _, ids in pairs(remotesNamed) do
		for _, id in ipairs(ids) do
			isRemote[id] = true
		end
	end

	local function add(list, key, line)
		list[key] = list[key] or {}
		table.insert(list[key], line)
	end

	-- line: what is near the call, it starts at position from. startIsCut: the real line starts earlier
	local function noteCall(script, call, at, lineNumber, line, from, startIsCut)
		local expr = receiver(line, at - from + 1)
		local path = expressionPath(expr, script, at, 0)
		local id = path and find(path)
		local targets = id and isRemote[id] and { id }
		if not targets then
			-- the path is not complete, but the name of a remote often says enough
			local name = path and path[#path] or expr:match('"([^"]+)"%)$') or expr:match("([%w_]+)$")
			targets = name and remotesNamed[name]
		end
		if startIsCut then -- the text for people begins at the call then
			line = line:sub(at - from + 1 - #expr)
			from = at - #expr
		end
		local text = "    " .. call[2] .. " " .. script.job.file .. ":" .. lineNumber .. "  "
			.. wholeCall(script.source, line, from, at, call)
		if targets and #targets <= 3 then
			for _, target in ipairs(targets) do
				add(index.uses, target, text)
			end
		else
			add(index.unknown, expr ~= "" and expr or "?", text)
		end
	end

	local function noteRequire(script, line, at)
		local argument = line:match("^%b()", at)
		if argument then
			local path = expressionPath(argument, script, script.pos, 0)
			local id = path and find(path)
			table.insert(index.requires, { from = script.job, to = id, text = argument })
			index.requiresOf[script.job] = (index.requiresOf[script.job] or 0) + 1
			if id then
				index.requiredBy[id] = (index.requiredBy[id] or 0) + 1
			end
		end
	end

	local seen, assetSeen = {}, {}
	for _, job in ipairs(State.scripts.jobs) do
		local source = job.kind == "lua" and not job.empty and job.text
		if source and seen[source] then
			job.sameAs = seen[source] -- the running copy of a StarterPlayer script has the same text
		elseif source then
			seen[source] = job
			local script = { job = job, source = source, path = namesTo(job.id), pos = 0 }
			local lineNumber, lineStart, lineEnd = 1, 1, source:find("\n", 1, true) or #source + 1
			for _, place in ipairs(Index.places(source)) do
				local at, what = place[1], place[2]
				while lineEnd < at do
					lineNumber, lineStart = lineNumber + 1, lineEnd + 1
					lineEnd = source:find("\n", lineStart, true) or #source + 1
				end
				local from = math.max(lineStart, at - Index.NEAR)
				local line = source:sub(from, math.min(lineEnd - 1, at + Index.NEAR))
				script.pos = at
				if what == "require" then
					noteRequire(script, line, at - from + 1)
				elseif what == "asset" then
					local asset = source:match("^%d+", at)
					if asset and not assetSeen[asset] then
						assetSeen[asset] = true
						table.insert(index.assets, asset .. "\t" .. State.classes[job.id] .. "\tsource\t" .. job.file .. ":" .. lineNumber)
					end
				else
					noteCall(script, what, at, lineNumber, line, from, from > lineStart)
				end
				pause()
			end
		end
		pause()
	end
	return index
end

--------------------------------------------------------------------------------
-- reports
--------------------------------------------------------------------------------

local function writeScriptList(index)
	local rows = { "# file\tclass\tlines\trequires\trequired by\tpath\tnote" }
	for _, job in ipairs(State.scripts.jobs) do
		local original = job.sameAs or job
		local note = job.empty and "no bytecode" or job.sameAs and "same text as " .. job.sameAs.file
			or job.kind == "luac" and "only the bytecode" or not job.file and "nothing could be read" or ""
		if job.kind == "lua" and not original.lineCount then
			original.lineCount = select(2, original.text:gsub("\n", "")) + 1
		end
		table.insert(rows, table.concat({
			job.file or "-",
			State.classes[job.id],
			original.lineCount or "-",
			index and (index.requiresOf[original] or 0) or "-",
			index and (index.requiredBy[job.id] or 0) or "-",
			pathText(job.id),
			note,
		}, "\t"))
		pause()
	end
	writeFile("scripts.txt", table.concat(rows, "\n"))
end

local function writeRequires(index)
	local rows, last = { "# a script, below it what it requires. ? = only known while the game runs, or not in the dump" }, nil
	for _, entry in ipairs(index.requires) do
		if entry.from ~= last then
			last = entry.from
			table.insert(rows, "\n" .. pathText(last.id) .. "  (" .. last.file .. ")")
		end
		table.insert(rows, "    " .. (entry.to and pathText(entry.to) or "? " .. visible(entry.text)))
		pause()
	end
	writeFile("requires.txt", table.concat(rows, "\n"))
end

local function writeScriptLists()
	local index
	if CONFIG.ScriptIndex and #State.scripts.jobs > 0 then
		local ok, result = pcall(Index.run)
		if ok then
			index = result
		else
			problem("script index failed", "remotes.txt and scripts.txt come without it", result)
		end
	end
	if #State.scripts.jobs > 0 then
		writeScriptList(index)
	end
	if index then
		writeRequires(index)
		writeRemotes(index)
		table.move(index.assets, 1, #index.assets, #State.assets + 1, State.assets)
	end
end

local function writeAssets()
	table.sort(State.assets)
	local rows, lastId = { "# id\tclass\tprop\tpath" }, nil
	for i, row in ipairs(State.assets) do
		if row ~= State.assets[i - 1] then
			rows[#rows + 1] = row
			local id = row:match("^[^\t]*")
			if id ~= lastId then
				State.assetCount += 1
				lastId = id
			end
		end
	end
	writeFile("assets.txt", table.concat(rows, "\n"))
end

local function writePlayers()
	local rows = {}
	for _, player in ipairs(game:GetService("Players"):GetPlayers()) do
		local char = player.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		table.insert(rows, string.format("%s\tuserId=%d\tdisplay=%s\thumanoid=%s\tpos=%s", player.Name, player.UserId,
			visible(player.DisplayName), tostring(char and char:FindFirstChildOfClass("Humanoid") ~= nil),
			tostring(root and root.Position)))
	end
	writeFile("players.txt", table.concat(rows, "\n"))
end

local function status()
	if State.stop then
		return "FAILED: " .. State.stop
	elseif not State.finished then
		return "NOT FINISHED. The dump is still running, or it was stopped before the end"
	elseif #State.problems > 0 then
		return "complete, with " .. #State.problems .. (#State.problems == 1 and " kind" or " kinds") .. " of problems"
	end
	return "complete"
end

-- how many scripts have readable text, and how many have no code on the client at all
local function countScripts()
	local readable, empty = 0, 0
	for _, job in ipairs(State.scripts and State.scripts.jobs or {}) do
		if job.empty then
			empty += 1
		elseif job.kind == "lua" then
			readable += 1
		end
	end
	return readable, empty
end

-- how many remotes there are, and how many of them Roblox puts into every game
local function countRemotes()
	local all, robloxOwn = 0, 0
	for _, entry in ipairs(State.remotes) do
		if entry.isRemote then
			all += 1
			robloxOwn += entry.isRobloxOwn and 1 or 0
		end
	end
	return all, robloxOwn
end

-- "69,391 objects, 330 of 337 scripts, 38 remotes"
local function countsText()
	local text = comma(State.count) .. " objects, "
	if CONFIG.DecompileScripts then
		text ..= comma((countScripts())) .. " of " .. comma(#State.scriptIds) .. " scripts, "
	end
	return text .. comma((countRemotes())) .. " remotes"
end

-- a value of the game itself; some clients do not have all of them
local function ofGame(name)
	local ok, value = pcall(readOne, game, name)
	return ok and visible(tostring(value)) or "unknown"
end

local function streamingText()
	local ok, on = pcall(function()
		return game:GetService("Workspace").StreamingEnabled
	end)
	if not ok or type(on) ~= "boolean" then
		return "unknown"
	end
	return on and "on. Objects far away from you may be missing, because the game had not sent them" or "off"
end

-- the files of the dump and what they are good for, in the order a person needs them
local function whatToOpen()
	local rows = {}
	for _, row in ipairs({
		{ "tree.txt", "every object, like the Explorer in Studio" },
		{ "scripts.txt", "which file in scripts/ is which script, and who requires it" },
		{ "remotes.txt", "every remote (how the game talks to its server), and the script lines that use it" },
		{ "assets.txt", "ids of pictures, sounds, meshes and animations" },
		{ "data/props.txt", "the settings of every object. Large: open it with an editor for code, not with Notepad" },
		{ "data/nodes.ndjson", "the same for programs, one object per line" },
		{ "rebuild/rebuild.lua", "a script that builds the map again. Nobody has tried it in Studio yet" },
		{ "players.txt", "the players on the server" },
	}) do
		if State.opened[row[1]] then
			table.insert(rows, string.format("  %-20s %s", row[1], row[2]))
		end
	end
	return rows
end

-- Written three times: as a test before anything is read, after the list of objects, and as the very last file.
-- Returns true, or false and the reason
local function writeSummary()
	local players = game:GetService("Players")
	local propsFrom, times, classes = {}, {}, {}
	for _, source in ipairs(sortedKeys(State.propsFrom)) do
		table.insert(propsFrom, source .. " for " .. State.propsFrom[source] .. (State.propsFrom[source] == 1 and " class" or " classes"))
	end
	for _, name in ipairs({ "list", "read", "scripts", "index", "files" }) do
		table.insert(times, (name == "scripts" and "waiting for " or "") .. name .. string.format(" %.2f s", State.times[name] or 0))
	end
	for _, class in ipairs(sortedKeys(State.byClass)) do
		table.insert(classes, string.format("%-40s %d", class, State.byClass[class]))
	end
	local took = os.clock() - State.startedAt
	local readable, empty = countScripts()
	local remotes, robloxOwn = countRemotes()

	local rows = {
		visible(State.title),
		"Saved on " .. os.date("%Y-%m-%d at %H:%M") .. (State.finished and ", took " .. duration(took) or ""),
		countsText() .. (CONFIG.CollectAssets and ", " .. comma(State.assetCount) .. " asset ids" or ""),
		"Status:  " .. visible(status()),
	}
	local files = whatToOpen()
	if #files > 0 then
		table.insert(rows, "\nWHAT TO OPEN FIRST")
		table.move(files, 1, #files, #rows + 1, rows)
		table.insert(rows, "A setting that is not listed has its default value.")
		table.insert(rows, "The files hold the names of players who were on the server. Look through them before you share a dump.")
	end
	table.insert(rows, "\nDETAILS")
	for _, row in ipairs({
		"GameDumper v" .. VER,
		"Title:   " .. visible(State.title),
		"Date:    " .. os.date("%Y-%m-%d %H:%M:%S"),
		"Name:    " .. ofGame("Name"),
		"PlaceId: " .. ofGame("PlaceId"),
		"GameId:  " .. ofGame("GameId"),
		"PlaceVersion: " .. ofGame("PlaceVersion"),
		"Creator: " .. ofGame("CreatorId") .. " (" .. ofGame("CreatorType") .. ")",
		"Player:  " .. (CONFIG.SnapshotPlayers and tostring(players.LocalPlayer and players.LocalPlayer.Name) or "not saved, SnapshotPlayers is off"),
		"Streaming: " .. streamingText(),
		"Skipped: " .. (#State.skipped > 0 and table.concat(State.skipped, ", ") or "-"),
		"Properties from: " .. (#propsFrom > 0 and table.concat(propsFrom, ", ") or "-"),
		"Decompiler: " .. tostring((gfn("decompile") or gfn("decompile_script") or gfn("getscriptbytecode")) ~= nil),
		"Instances: " .. State.count,
		"Scripts: " .. (CONFIG.DecompileScripts and string.format("%d of %d readable, %d of them copies, %d without bytecode", readable,
			#State.scriptIds, State.scripts and State.scripts.copies or 0, empty) or "switched off"),
		"Remotes: " .. remotes .. ", " .. robloxOwn .. " of them Roblox's own",
		"Truncated strings: " .. State.truncated,
		"Errors: " .. State.errors,
		"Duration: " .. string.format("%.2fs", took),
		"Time per step: " .. table.concat(times, ", ") .. ", longest pause for the game " .. string.format("%.2f s", State.longest),
	}) do
		table.insert(rows, row)
	end
	if #State.problems > 0 then
		table.insert(rows, "\n-- problems --")
		for _, entry in ipairs(State.problems) do
			table.insert(rows, string.format("%6d  %s", entry.count, entry.kind))
			for _, example in ipairs(entry.examples) do
				table.insert(rows, "        " .. example)
			end
		end
	end
	if #classes > 0 then
		table.insert(rows, "\n-- class breakdown --")
		table.move(classes, 1, #classes, #rows + 1, rows)
	end
	-- not through writeFile: after a full disk this one is still worth a try
	return pcall(gfn("writefile"), State.root .. "summary.txt", table.concat(rows, "\n") .. "\n")
end

--------------------------------------------------------------------------------
-- a dump from start to end
--------------------------------------------------------------------------------

-- The name on the website, nil when it does not come within 5 seconds.
-- The name of the DataModel is no help, it is "Game" or "Ugc" in every game
local function gameTitle()
	local market = game:GetService("MarketplaceService")
	local title, done = nil, false
	local function ask()
		local ok, info = pcall(function()
			return market:GetProductInfoAsync(game.PlaceId)
		end)
		if not ok then -- clients that only have the older name
			ok, info = pcall(function()
				return market:GetProductInfo(game.PlaceId)
			end)
		end
		if ok and type(info) == "table" and type(info.Name) == "string" and info.Name ~= "" then
			title = info.Name
		end
		done = true
	end
	if not State.spawn then
		ask()
		return title
	end
	State.spawn(ask)
	local began = os.clock()
	while not done and os.clock() - began < 5 do
		nextFrame()
	end
	return title
end

-- a game that has not loaded yet gives an empty dump
local function waitForGame()
	local function loaded()
		local ok, answer = pcall(function()
			return game:IsLoaded()
		end)
		return not ok or answer == true
	end
	if loaded() or not State.canWait then
		return
	end
	log("The game is still loading. Waiting for it, 60 seconds at most.")
	local began = os.clock()
	while not loaded() and os.clock() - began < 60 do
		nextFrame()
	end
	if not loaded() then
		problem("the game never finished loading", "after 60 seconds", "objects may be missing")
	end
end

-- "<title>_<YYYY-MM-DD>_<HH-MM-SS>" in local time; a second dump within the same second gets " (2)"
local function dumpFolderName(title)
	local fallback = "place" .. tostring(game.PlaceId)
	local safe = sanitize(title or "", fallback, 60):gsub("[%.%s]+$", "") -- Windows drops trailing dots and spaces
	local base = (safe ~= "" and safe or fallback) .. "_" .. os.date("%Y-%m-%d_%H-%M-%S")
	local name, n = base, 1
	while folderExists(CONFIG.OutputFolder .. "/" .. name) do
		n += 1
		name = base .. " (" .. n .. ")"
	end
	return name
end

-- one step of the dump: timed, and an error in it does not cost the steps after it
local function step(name, fn)
	if State.stop then
		return
	end
	local began = os.clock()
	State.phase, State.frameStart = name, began
	local ok, err = pcall(fn)
	if not ok then
		problem("step failed", name, err)
	end
	State.times[name] = (State.times[name] or 0) + os.clock() - began
end

-- nothing was started. Says why, in the console and in the game
local function refuse(why)
	log(why)
	notify(why, 20)
	return { ok = false, count = 0, errors = 1, reason = why }
end

local function dump()
	if not State.canWait or not State.spawn then
		problem("no task library", "this executor has no task.wait or task.spawn", "the game stands still during the dump, and a script that hangs the decompiler hangs the dump")
	end
	waitForGame()
	local title = gameTitle()
	State.title = title or "place " .. ofGame("PlaceId")
	if CONFIG.FolderPerDump then
		State.root = CONFIG.OutputFolder .. "/" .. dumpFolderName(title) .. "/"
	end
	log("Saving \"" .. visible(State.title) .. "\".")
	notify("Saving \"" .. visible(State.title) .. "\". There is a message like this when it is done.", 6)

	-- a disk that is full, or a folder nobody may write to, shows now and not after a minute of reading
	makeFolders(State.root)
	local saved, why = writeSummary()
	if saved then
		saved, why = pcall(gfn("appendfile"), State.root .. "summary.txt", "\n")
	end
	State.canSave = saved
	if not saved then
		State.stop = "could not write to " .. State.root .. " (" .. tostring(why) .. "). Is the disk full? Nothing was saved."
	end

	-- the quick part: from here on a dump that is cut off still has the tree, the remotes and a summary
	step("list", function()
		listObjects()
		if State.count == 0 then
			State.stop = "the game has no objects. Wait until you are in the game, then run it again."
			return
		end
		writeInteresting()
		writeRemotes()
		flushAll()
		writeSummary()
	end)
	step("read", function()
		if CONFIG.SaveRebuild then
			Rebuild.start()
		end
		State.readStart = os.clock()
		Scripts.start()
		saveObjects()
	end)
	step("scripts", Scripts.finish)
	step("index", writeScriptLists)
	step("files", function()
		if CONFIG.CollectAssets then
			writeAssets()
		end
		if CONFIG.SnapshotPlayers then
			writePlayers()
		end
		if State.rebuild then
			Rebuild.finish()
		end
		for _ = 1, 3 do
			flushAll() -- does nothing when all is written; three failures in a row are a failed dump
		end
	end)
end

-- the last lines in the console
local function report()
	for _, entry in ipairs(State.problems) do
		log("Problem, " .. (entry.count == 1 and "once" or comma(entry.count) .. " times") .. ": " .. entry.kind .. ", for example " .. entry.examples[1])
	end
	if State.stop then
		log("FAILED: " .. State.stop)
		notify("Failed: " .. State.stop, 20)
		return
	end
	local _, empty = countScripts()
	if empty > 0 then
		log(comma(empty) .. (empty == 1 and " script has" or " scripts have") .. " no code on the client. That is normal.")
	end
	local done = "Done in " .. duration(os.clock() - State.startedAt) .. ". " .. countsText() .. "."
	log(done)
	log("Folder: " .. State.root:gsub("/$", "") .. "  (in the workspace folder of your executor)")
	notify(done, 15)
end

-- DumpGame(). Returns { ok, count, errors, output }, and reason when it failed or was not started
local function run(given)
	local other = Lock.other()
	if other then
		local percent = type(other.percent) == "number" and other.percent > 0 and " (" .. other.percent .. " %)" or ""
		return refuse("A dump is already running" .. percent .. ". Wait until it says Done.")
	end
	CONFIG = table.clone(SETTINGS)
	local settings, mistake = Options.check(given)
	if not settings then
		return refuse(mistake .. " Nothing was saved.")
	end
	CONFIG = settings
	local missing = {}
	for _, name in ipairs({ "writefile", "appendfile", "makefolder" }) do
		if not gfn(name) then
			table.insert(missing, name)
		end
	end
	if #missing > 0 then
		return refuse("This executor cannot save files (" .. table.concat(missing, ", ") .. (#missing == 1 and " is" or " are")
			.. " missing). Nothing was saved.")
	end

	State = newState()
	State.lock = Lock.take()
	local ok, err = pcall(dump)
	if not ok then
		State.stop = "an error in the dumper: " .. tostring(err)
	end
	State.finished = true
	if State.canSave then
		writeSummary()
	end
	Lock.free(State.lock)
	report()
	local result = { ok = State.stop == nil, count = State.count, errors = State.errors, output = State.root, reason = State.stop }
	-- Let go of the game and of all texts, tens of MB for a large game. A new State and not nil, because a decompiler that
	-- answers after the end still looks at it
	State = newState()
	table.clear(values)
	return result
end

local Dumper = {
	Config = SETTINGS, -- a change here counts for every dump after it
	Version = VER,
	Run = run,
	Serializers = Types,
	Index = Index,
}

local function expose(name, value)
	MODENV[name] = value
	if type(getgenv) == "function" then
		local ok, env = pcall(getgenv)
		if ok and type(env) == "table" then
			pcall(rawset, env, name, value)
		end
	end
	pcall(rawset, _G, name, value)
end

--------------------------------------------------------------------------------
-- the properties of every class, made by tools/make_props.py
--------------------------------------------------------------------------------

Properties.list = [[
Class:Superclass:Properties
Accessory:Accoutrement:AccessoryType
AccessoryDescription:Instance:AccessoryType,AssetId,Instance,IsLayered,Order,Position,Rotation,Scale
Accoutrement:Instance:AttachmentPoint
Actor:Model:
AdGui:SurfaceGuiBase:AdShape,EnableVideoAds,FallbackImage
AdPlacement:Instance:ActivationInstance,AdFormat,PlacementId
AdPortal:Instance:
AdvancedDragger:Instance:
AirController:ControllerBase:BalanceMaxTorque,BalanceSpeed,MaintainAngularMomentum,MaintainLinearMomentum,MoveMaxForce,TurnMaxTorque,TurnSpeedFactor
AlignOrientation:Constraint:AlignType,CFrame,LookAtPosition,MaxAngularVelocity,MaxTorque,Mode,PrimaryAxis,PrimaryAxisOnly,ReactionTorqueEnabled,Responsiveness,RigidityEnabled,SecondaryAxis
AlignPosition:Constraint:ApplyAtCenterOfMass,ForceLimitMode,ForceRelativeTo,MaxAxesForce,MaxForce,MaxVelocity,Mode,Position,ReactionForceEnabled,Responsiveness,RigidityEnabled
AngularVelocity:Constraint:AngularVelocity,MaxTorque,ReactionTorqueEnabled,RelativeTo
Animation:Instance:AnimationId
AnimationBinding:Instance:
AnimationClip:Instance:Loop,Priority
AnimationConstraint:Constraint:AngularDamping,AngularStrength,IsKinematic,LinearDamping,LinearStrength,MaxForce,MaxTorque,Transform
AnimationController:Instance:
AnimationGraphDefinition:AnimationClip:
AnimationNodeDefinition:Instance:NodeId,NodeType
AnimationPlayer:Instance:AutoPlay,Enabled,Loop,Speed,TimePosition
AnimationRigData:Instance:
AnimationValueNodeDefinition:Instance:NodeId,NodeType
AnimationValueOutputDefinition:Instance:
Animator:Instance:PreferLodEnabled
Annotation:Instance:
ArcHandles:HandlesBase:Axes
Atmosphere:Instance:Color,Decay,Density,Glare,Haze,Offset,StartDistance
AtmosphereSensor:SensorBase:
Attachment:Instance:CFrame,Visible
AudioAnalyzer:Instance:SpectrumEnabled,WindowSize
AudioChannelMixer:Instance:Layout
AudioChannelSplitter:Instance:Layout
AudioChorus:Instance:Bypass,Depth,Mix,Rate
AudioCompressor:Instance:Attack,Bypass,MakeupGain,Ratio,Release,Threshold
AudioDeviceInput:Instance:AccessType,Active,Muted,Player,Volume
AudioDeviceOutput:Instance:Player
AudioDistortion:Instance:Bypass,Level
AudioEcho:Instance:Bypass,DelayTime,DryLevel,Feedback,RampTime,WetLevel
AudioEmitter:Instance:AcousticSimulationEnabled,AudioInteractionGroup,DiffractionEnabled,DistanceAttenuationBounds,DistanceAttenuationMode,OcclusionEnabled,PositionInstance,PositionType,ReverbEnabled
AudioEqualizer:Instance:Bypass,HighGain,LowGain,MidGain,MidRange
AudioFader:Instance:Bypass,Volume
AudioFilter:Instance:Bypass,FilterType,Frequency,Gain,Q
AudioFlanger:Instance:Bypass,Depth,Mix,Rate
AudioGate:Instance:Attack,Bypass,Release,Threshold
AudioLimiter:Instance:Bypass,MaxLevel,Release
AudioListener:Instance:AcousticSimulationEnabled,AudioInteractionGroup,DiffractionEnabled,OcclusionEnabled,PositionInstance,PositionType,ReverbEnabled
AudioPitchShifter:Instance:Bypass,Pitch,WindowSize
AudioPlayer:Instance:Asset,AutoLoad,AutoPlay,IsPlaying,LoopRegion,Looping,PlaybackRegion,PlaybackSpeed,TimeLength,TimePosition,Volume
AudioRecorder:Instance:IsRecording,Layout,TimeLength
AudioReverb:Instance:Bypass,DecayRatio,DecayTime,Density,Diffusion,DryLevel,EarlyDelayTime,HighCutFrequency,LateDelayTime,LowShelfFrequency,LowShelfGain,ReferenceFrequency,WetLevel
AudioSearchParams:Instance:Album,Artist,AudioSubType,MaxDuration,MaxPageSize,MinDuration,SearchKeyword,SortType,Tag,Title
AudioSpeechToText:Instance:Enabled,Text
AudioStreamReader:Instance:Layout,WindowSize
AudioStreamWriter:Instance:Layout,WindowSize
AudioTextToSpeech:Instance:IsPlaying,Looping,Pitch,PlaybackSpeed,Speed,Text,TimeLength,TimePosition,VoiceId,Volume
AudioTremolo:Instance:Bypass,Depth,Duty,Frequency,Shape,Skew,Square
AudioWindSynthesizer:Instance:Enabled,PositionInstance,PositionType,Profile,Volume
AvatarAbilityRules:Instance:
AvatarAccessoryRules:Instance:AccessoryMode,BackAccessoryOverride,EnableEmissives,EnableSound,EnableSpawnEffects,EnableVFX,FaceAccessoryOverride,FrontAccessoryOverride,HairAccessoryOverride,HeadAccessoryOverride,LimitBounds,LimitMethod,NeckAccessoryOverride,ShoulderAccessoryOverride,WaistAccessoryOverride
AvatarAnimationRules:Instance:AnimationPacksMode,CheerEmoteOverride,ClimbAnimationOverride,Dance2EmoteOverride,Dance3EmoteOverride,DanceEmoteOverride,FallAnimationOverride,IdleAltAnimationOverride,IdleAnimationOverride,JumpAnimationOverride,LaughEmoteOverride,MoodAnimationOverride,PointEmoteOverride,RunAnimationOverride,SwimAnimationOverride,SwimIdleAnimationOverride,WalkAnimationOverride,WaveEmoteOverride
AvatarBodyRules:Instance:AvatarType,BuildMode,CustomBuildBodyType,CustomBuildHead,CustomBuildHeight,CustomBuildProportions,CustomBuildWidth,CustomWorldHeight,HeadOverride,LeftArmOverride,LeftLegOverride,RightArmOverride,RightLegOverride,ScaleMode,TorsoOverride
AvatarClothingRules:Instance:ClassicPantsOverride,ClassicShirtOverride,ClassicTShirtOverride,ClothingMode,DressSkirtAccessoryOverride,JacketAccessoryOverride,LeftShoeAccessoryOverride,LimitBounds,PantsAccessoryOverride,RightShoeAccessoryOverride,ShirtAccessoryOverride,ShortsAccessoryOverride,SweaterAccessoryOverride,TShirtAccessoryOverride
AvatarCollisionRules:Instance:BodyPartsCollidableOnDeath,CollisionMode,HitboxSize,SingleColliderSize,TouchAndQueryDetectionMode
AvatarEffectDescription:Instance:AssetId,EffectType
AvatarRules:Instance:
Backpack:Instance:
BackpackItem:Model:TextureId
BallSocketConstraint:Constraint:LimitsEnabled,MaxFrictionTorque,Radius,Restitution,TwistLimitsEnabled,TwistLowerAngle,TwistUpperAngle,UpperAngle
BasePart:PVInstance:Anchored,AudioCanCollide,BackSurface,BottomSurface,BrickColor,CFrame,CanCollide,CanQuery,CanTouch,CastShadow,CollisionGroup,Color,CustomPhysicalProperties,EnableFluidForces,FrontSurface,LeftSurface,Locked,Massless,Material,MaterialVariant,PivotOffset,Reflectance,RightSurface,RootPriority,Size,TopSurface,Transparency
BasePlayerGui:Instance:
BaseRemoteEvent:Instance:
BaseScript:LuaSourceContainer:Disabled,Enabled,RunContext
BaseWrap:Instance:CageMeshId,CageOrigin,ImportOrigin
Beam:Instance:Attachment0,Attachment1,Brightness,Color,CurveSize0,CurveSize1,Enabled,FaceCamera,LightEmission,LightInfluence,Segments,Texture,TextureLength,TextureMode,TextureSpeed,Transparency,Width0,Width1,ZOffset
BevelMesh:DataModelMesh:
BillboardGui:LayerCollector:Active,Adornee,AlwaysOnTop,Brightness,ClipsDescendants,DistanceStep,ExtentsOffset,ExtentsOffsetWorldSpace,LightInfluence,MaxDistance,PlayerToHideFrom,Size,SizeOffset,StudsOffset,StudsOffsetWorldSpace
BinaryStringValue:ValueBase:
BindableEvent:Instance:
BindableFunction:Instance:
BlockMesh:BevelMesh:
BloomEffect:PostEffect:Intensity,Size,Threshold
BlurEffect:PostEffect:Size
BodyAngularVelocity:BodyMover:AngularVelocity,MaxTorque,P
BodyColors:CharacterAppearance:HeadColor,HeadColor3,LeftArmColor,LeftArmColor3,LeftLegColor,LeftLegColor3,RightArmColor,RightArmColor3,RightLegColor,RightLegColor3,TorsoColor,TorsoColor3
BodyForce:BodyMover:Force
BodyGyro:BodyMover:CFrame,D,MaxTorque,P
BodyMover:Instance:
BodyPartDescription:Instance:AssetId,BodyPart,Color,HeadShape,Instance
BodyPosition:BodyMover:D,MaxForce,P,Position
BodyThrust:BodyMover:Force,Location
BodyVelocity:BodyMover:MaxForce,P,Velocity
Bone:Attachment:Transform
BoolValue:ValueBase:Value
BoxHandleAdornment:HandleAdornment:DoubleSided,Shading,Size
Breakpoint:Instance:
BrickColorValue:ValueBase:Value
BubbleChatConfiguration:TextChatConfigurations:AdorneeName,BackgroundColor3,BackgroundTransparency,BubbleDuration,BubblesSpacing,Enabled,FontFace,LocalPlayerStudsOffset,MaxBubbles,MaxDistance,MinimizeDistance,TailVisible,TextColor3,TextSize,VerticalStudsOffset
BubbleChatMessageProperties:TextChatMessageProperties:BackgroundColor3,BackgroundTransparency,FontFace,TailVisible,TextColor3,TextSize
BuoyancySensor:SensorBase:FullySubmerged,TouchingSurface
CFrameValue:ValueBase:Value
CSGDictionaryService:FlyweightService:
Camera:PVInstance:CFrame,CameraSubject,CameraType,DiagonalFieldOfView,FieldOfView,FieldOfViewMode,Focus,HeadLocked,HeadScale,MaxAxisFieldOfView,OrthographicMode,OrthographicSize,ProjectionType,VRTiltAndRollEnabled,ViewStretch,ViewportSize
CanvasGroup:GuiObject:GroupColor3,GroupTransparency
ChannelTabsConfiguration:TextChatConfigurations:AbsolutePosition,AbsoluteSize,BackgroundColor3,BackgroundTransparency,Enabled,FontFace,HoverBackgroundColor3,SelectedTabTextColor3,TextColor3,TextSize,TextStrokeColor3,TextStrokeTransparency
CharacterAppearance:Instance:
CharacterMesh:CharacterAppearance:BaseTextureId,BodyPart,MeshId,OverlayTextureId
ChatInputBarConfiguration:TextChatConfigurations:AbsolutePosition,AbsoluteSize,AutocompleteEnabled,BackgroundColor3,BackgroundTransparency,Enabled,FontFace,KeyboardKeyCode,PlaceholderColor3,TargetTextChannel,TextBox,TextColor3,TextSize,TextStrokeColor3,TextStrokeTransparency
ChatWindowConfiguration:TextChatConfigurations:AbsolutePosition,AbsoluteSize,BackgroundColor3,BackgroundTransparency,Enabled,FontFace,HeightScale,HorizontalAlignment,TextChannelDisplayMode,TextColor3,TextSize,TextStrokeColor3,TextStrokeTransparency,VerticalAlignment,WidthScale
ChorusSoundEffect:SoundEffect:Depth,Mix,Rate
ClickDetector:Instance:CursorIcon,MaxActivationDistance
ClimbController:ControllerBase:AccelerationTime,BalanceMaxTorque,BalanceSpeed,MoveMaxForce
Clothing:CharacterAppearance:Color3
CloudLocalizationTable:LocalizationTable:
Clouds:Instance:Color,Cover,Density,Enabled
CollectionService:Instance:
Color3Value:ValueBase:Value
ColorCorrectionEffect:PostEffect:Brightness,ColorLutIntensity,Contrast,Saturation,TintColor
ColorGradingEffect:PostEffect:TonemapperPreset
CompositeValueCurve:Instance:CurveType
CompressorSoundEffect:SoundEffect:Attack,GainMakeup,Ratio,Release,SideChain,Threshold
ConeHandleAdornment:HandleAdornment:DoubleSided,Height,Hollow,Radius,Shading
Configuration:Instance:
Constraint:Instance:Attachment0,Attachment1,Color,Enabled,Visible
ControlState:Instance:Owner
Controller:Instance:
ControllerBase:Instance:BalanceRigidityEnabled,MoveSpeedFactor
ControllerManager:Instance:ActiveController,BaseMoveSpeed,BaseTurnSpeed,ClimbSensor,FacingDirection,GroundSensor,MovingDirection,RootPart,UpDirection
ControllerPartSensor:ControllerSensor:HitFrame,HitNormal,LadderSearchHeight,LadderSearchOffset,SearchDistance,SensedMaterial,SensedPart,SensorMode
ControllerSensor:SensorBase:
CornerWedgePart:BasePart:
CurveAnimation:AnimationClip:
CustomEvent:Instance:
CustomEventReceiver:Instance:Source
CustomFaceControls:FaceControls:
CustomLog:Instance:
CylinderHandleAdornment:HandleAdornment:Angle,DoubleSided,Height,InnerRadius,Radius,Shading
CylinderMesh:BevelMesh:
CylindricalConstraint:SlidingBallConstraint:AngularActuatorType,AngularLimitsEnabled,AngularResponsiveness,AngularRestitution,AngularSpeed,AngularVelocity,InclinationAngle,LowerAngle,MotorMaxAngularAcceleration,MotorMaxTorque,RotationAxisVisible,ServoMaxTorque,TargetAngle,UpperAngle
DataModelMesh:Instance:Offset,Scale,VertexColor
DataStoreGetOptions:Instance:UseCache
DataStoreIncrementOptions:Instance:
DataStoreOptions:Instance:AllScopes
DataStoreSetOptions:Instance:
Decal:FaceInstance:Color3,ColorMap,EmissiveStrength,EmissiveTint,ResampleMode,Rotation,Texture,Transparency,UVOffset,UVScale,ZIndex
DepthOfFieldEffect:PostEffect:FarIntensity,FocusDistance,InFocusRadius,NearIntensity
Dialog:Instance:BehaviorType,ConversationDistance,GoodbyeChoiceActive,GoodbyeDialog,InUse,InitialPrompt,Purpose,Tone,TriggerDistance,TriggerOffset
DialogChoice:Instance:GoodbyeChoiceActive,GoodbyeDialog,ResponseDialog,UserDialog
DigitsRigDescription:Instance:Index1,Index1TposeAdjustment,Index2,Index2TposeAdjustment,Index3,Index3TposeAdjustment,IndexRange,IndexSize,Middle1,Middle1TposeAdjustment,Middle2,Middle2TposeAdjustment,Middle3,Middle3TposeAdjustment,MiddleRange,MiddleSize,Pinky1,Pinky1TposeAdjustment,Pinky2,Pinky2TposeAdjustment,Pinky3,Pinky3TposeAdjustment,PinkyRange,PinkySize,Ring1,Ring1TposeAdjustment,Ring2,Ring2TposeAdjustment,Ring3,Ring3TposeAdjustment,RingRange,RingSize,Side,Thumb1,Thumb1TposeAdjustment,Thumb2,Thumb2TposeAdjustment,Thumb3,Thumb3TposeAdjustment,ThumbRange,ThumbSize
DistortionSoundEffect:SoundEffect:Level
DoubleConstrainedValue:ValueBase:MaxValue,MinValue,Value
DragDetector:ClickDetector:ActivatedCursorIcon,ApplyAtCenterOfMass,Axis,DragFrame,DragStyle,Enabled,GamepadModeSwitchKeyCode,KeyboardModeSwitchKeyCode,MaxDragAngle,MaxDragTranslation,MaxForce,MaxTorque,MinDragAngle,MinDragTranslation,Orientation,PermissionPolicy,ReferenceInstance,ResponseStyle,Responsiveness,RunLocally,SecondaryAxis,TrackballRadialPullFactor,TrackballRollFactor,VRSwitchKeyCode,WorldAxis,WorldSecondaryAxis
Dragger:Instance:
DynamicRotate:JointInstance:BaseAngle
EchoSoundEffect:SoundEffect:Delay,DryLevel,Feedback,WetLevel
EqualizerSoundEffect:SoundEffect:HighGain,LowGain,MidGain
EulerRotationCurve:Instance:RotationOrder
ExperienceInviteOptions:Instance:InviteMessageId,InviteUser,LaunchData,PromptMessage
ExplorerFilter:Instance:
Explosion:Instance:BlastPressure,BlastRadius,DestroyJointRadiusPercent,ExplosionType,Position,TimeScale,Visible
FaceControls:Instance:ChinRaiser,ChinRaiserUpperLip,Corrugator,EyesLookDown,EyesLookLeft,EyesLookRight,EyesLookUp,FlatPucker,Funneler,JawDrop,JawLeft,JawRight,LeftBrowLowerer,LeftCheekPuff,LeftCheekRaiser,LeftDimpler,LeftEyeClosed,LeftEyeUpperLidRaiser,LeftInnerBrowRaiser,LeftLipCornerDown,LeftLipCornerPuller,LeftLipStretcher,LeftLowerLipDepressor,LeftNoseWrinkler,LeftOuterBrowRaiser,LeftUpperLipRaiser,LipPresser,LipsTogether,LowerLipSuck,MouthLeft,MouthRight,Pucker,RightBrowLowerer,RightCheekPuff,RightCheekRaiser,RightDimpler,RightEyeClosed,RightEyeUpperLidRaiser,RightInnerBrowRaiser,RightLipCornerDown,RightLipCornerPuller,RightLipStretcher,RightLowerLipDepressor,RightNoseWrinkler,RightOuterBrowRaiser,RightUpperLipRaiser,TongueDown,TongueOut,TongueUp,UpperLipSuck
FaceInstance:Instance:Face
Feature:Instance:FaceId,InOut,LeftRight,TopBottom
FeatureMatchingTable:Instance:
FileMesh:DataModelMesh:MeshId,TextureId
Fire:Instance:Color,Enabled,Heat,SecondaryColor,Size,TimeScale
Flag:Tool:TeamColor
FlagStand:Part:TeamColor
FlangeSoundEffect:SoundEffect:Depth,Mix,Rate
FloatCurve:Instance:
FloorWire:GuiBase3d:CycleOffset,From,StudsBetweenTextures,Texture,TextureSize,To,Velocity,WireRadius
FluidForceSensor:SensorBase:
FlyweightService:Instance:
Folder:Instance:IconTint
FollowRotationBoneBehavior:Instance:CounterRotate,Driver,Weight
FollowTwistBoneBehavior:Instance:Axis,AxisMode,CounterRotate,Driver,EndBone,StartBone,Weight
ForceField:Instance:Visible
FormFactorPart:BasePart:
Frame:GuiObject:Style
FunctionalTest:Instance:Description
GeneratedFolder:Folder:
GetTextBoundsParams:Instance:Font,RichText,Size,Text,Width
Glue:JointInstance:F0,F1,F2,F3
GroundController:ControllerBase:AccelerationLean,AccelerationTime,BalanceMaxTorque,BalanceSpeed,DecelerationTime,Friction,FrictionWeight,GroundOffset,StandForce,StandSpeed,TurnSpeedFactor
GuiBase:Instance:
GuiBase2d:GuiBase:AbsolutePosition,AbsoluteRotation,AbsoluteSize,SelectionBehaviorDown,SelectionBehaviorLeft,SelectionBehaviorRight,SelectionBehaviorUp,SelectionGroup
GuiBase3d:GuiBase:Color3,Transparency,Visible
GuiButton:GuiObject:AutoButtonColor,HoverHapticEffect,Modal,PressHapticEffect,Selected,Style
GuiLabel:GuiObject:
GuiMain:ScreenGui:
GuiObject:GuiBase2d:Active,AnchorPoint,AutomaticSize,BackgroundColor3,BackgroundTransparency,BorderColor3,BorderMode,BorderSizePixel,ClipsDescendants,InputSink,Interactable,LayoutOrder,NextSelectionDown,NextSelectionLeft,NextSelectionRight,NextSelectionUp,Position,Rotation,Selectable,SelectionImageObject,SelectionOrder,Size,SizeConstraint,Visible,ZIndex
GuiService:Instance:AutoSelectGuiEnabled,GuiNavigationEnabled,SelectedObject,TouchControlsEnabled
HandleAdornment:PVAdornment:AdornCullingMode,AlwaysOnTop,CFrame,SizeRelativeOffset,ZIndex
Handles:HandlesBase:Faces,Style
HandlesBase:PartAdornment:
HapticEffect:Instance:Looped,Position,Radius,Type
Hat:Accoutrement:
HeightmapImporterService:Instance:
HiddenSurfaceRemovalAsset:Instance:
Highlight:Instance:Adornee,DepthMode,Enabled,FillColor,FillTransparency,OutlineColor,OutlineTransparency
HingeConstraint:Constraint:ActuatorType,AngularResponsiveness,AngularSpeed,AngularVelocity,LimitsEnabled,LowerAngle,MotorMaxAcceleration,MotorMaxTorque,Radius,Restitution,ServoMaxTorque,TargetAngle,UpperAngle
Hint:Message:
Hole:Feature:
HopperBin:BackpackItem:Active,BinType
HttpService:Instance:HttpEnabled
Humanoid:Instance:AutoJumpEnabled,AutoRotate,AutomaticScalingEnabled,BreakJointsOnDeath,CameraOffset,DisplayDistanceType,DisplayName,EvaluateStateMachine,Health,HealthDisplayDistance,HealthDisplayType,HipHeight,JumpHeight,JumpPower,MaxHealth,MaxSlopeAngle,NameDisplayDistance,NameOcclusion,PlatformStand,RequiresNeck,RigType,Sit,TargetPoint,UseJumpPower,WalkSpeed,WalkToPart,WalkToPoint
HumanoidController:Controller:
HumanoidDescription:Instance:BackAccessory,BodyTypeScale,ClimbAnimation,DepthScale,Face,FaceAccessory,FallAnimation,FrontAccessory,GraphicTShirt,HairAccessory,HatAccessory,Head,HeadColor,HeadScale,HeightScale,IdleAnimation,JumpAnimation,LeftArm,LeftArmColor,LeftLeg,LeftLegColor,MoodAnimation,NeckAccessory,Pants,ProportionScale,RightArm,RightArmColor,RightLeg,RightLegColor,RunAnimation,Shirt,ShouldersAccessory,StaticFacialAnimation,SwimAnimation,Torso,TorsoColor,UseAvatarSettings,WaistAccessory,WalkAnimation,WidthScale
HumanoidRigDescription:Instance:Chest,ChestRangeMax,ChestRangeMin,ChestSize,ChestTposeAdjustment,HeadBase,HeadBaseRangeMax,HeadBaseRangeMin,HeadBaseSize,HeadBaseTposeAdjustment,LeftAnkle,LeftAnkleRangeMax,LeftAnkleRangeMin,LeftAnkleSize,LeftAnkleTposeAdjustment,LeftClavicle,LeftClavicleRangeMax,LeftClavicleRangeMin,LeftClavicleSize,LeftClavicleTposeAdjustment,LeftElbow,LeftElbowRangeMax,LeftElbowRangeMin,LeftElbowSize,LeftElbowTposeAdjustment,LeftHip,LeftHipRangeMax,LeftHipRangeMin,LeftHipSize,LeftHipTposeAdjustment,LeftKnee,LeftKneeRangeMax,LeftKneeRangeMin,LeftKneeSize,LeftKneeTposeAdjustment,LeftShoulder,LeftShoulderRangeMax,LeftShoulderRangeMin,LeftShoulderSize,LeftShoulderTposeAdjustment,LeftToeBase,LeftToeBaseRangeMax,LeftToeBaseRangeMin,LeftToeBaseSize,LeftToeBaseTposeAdjustment,LeftWrist,LeftWristRangeMax,LeftWristRangeMin,LeftWristSize,LeftWristTposeAdjustment,Neck,NeckRangeMax,NeckRangeMin,NeckSize,NeckTposeAdjustment,OriginOffset,RightAnkle,RightAnkleRangeMax,RightAnkleRangeMin,RightAnkleSize,RightAnkleTposeAdjustment,RightClavicle,RightClavicleRangeMax,RightClavicleRangeMin,RightClavicleSize,RightClavicleTposeAdjustment,RightElbow,RightElbowRangeMax,RightElbowRangeMin,RightElbowSize,RightElbowTposeAdjustment,RightHip,RightHipRangeMax,RightHipRangeMin,RightHipSize,RightHipTposeAdjustment,RightKnee,RightKneeRangeMax,RightKneeRangeMin,RightKneeSize,RightKneeTposeAdjustment,RightShoulder,RightShoulderRangeMax,RightShoulderRangeMin,RightShoulderSize,RightShoulderTposeAdjustment,RightToeBase,RightToeBaseRangeMax,RightToeBaseRangeMin,RightToeBaseSize,RightToeBaseTposeAdjustment,RightWrist,RightWristRangeMax,RightWristRangeMin,RightWristSize,RightWristTposeAdjustment,Root,RootRangeMax,RootRangeMin,RootSize,RootTposeAdjustment,Spine,SpineRangeMax,SpineRangeMin,SpineSize,SpineTposeAdjustment,Waist,WaistRangeMax,WaistRangeMin,WaistSize,WaistTposeAdjustment
IKControl:Instance:ChainRoot,Enabled,EndEffector,EndEffectorOffset,Offset,Pole,Priority,SmoothTime,Target,Type,Weight
ImageButton:GuiButton:HoverImage,Image,ImageColor3,ImageRectOffset,ImageRectSize,ImageTransparency,PressedImage,ResampleMode,ScaleType,SliceCenter,SliceScale,TileSize
ImageHandleAdornment:HandleAdornment:DoubleSided,Image,Size
ImageLabel:GuiLabel:Image,ImageColor3,ImageRectOffset,ImageRectSize,ImageTransparency,ResampleMode,ScaleType,SliceCenter,SliceScale,TileSize
InputAction:Instance:DisplayName,Enabled,Type
InputActionLabel:GuiObject:FontFace,ImageColor3,ImageTransparency,InputAction,TextColor3,TextSize,TextTransparency,TextWrapped,TextXAlignment,TextYAlignment
InputBinding:Instance:Backward,ClampMagnitudeToOne,Deadzone,DisplayImage,DisplayName,Down,Forward,KeyCode,Left,PointerIndex,PressedThreshold,PrimaryModifier,ReleasedThreshold,ResponseCurve,Right,Scale,SecondaryModifier,Type,UIButton,UIModifier,Up,Vector2Scale,Vector3Scale
InputContext:Instance:Enabled,Priority,Sink
Instance:Object:Archivable,Name
InstanceAdornment:GuiBase3d:Adornee
IntConstrainedValue:ValueBase:MaxValue,MinValue,Value
IntValue:ValueBase:Value
IntersectOperation:PartOperation:
JointInstance:Instance:C0,C1,Enabled,Part0,Part1
Keyframe:Instance:Time
KeyframeMarker:Instance:Value
KeyframeSequence:AnimationClip:
LayerCollector:GuiBase2d:Enabled,InputSinkEnabled,ResetOnSpawn,ZIndexBehavior
Light:Instance:Brightness,Color,Enabled,Shadows
Lighting:Instance:Ambient,AmbientOcclusionIntensity,Brightness,ClockTime,ColorShift_Bottom,ColorShift_Top,EnvironmentDiffuseScale,EnvironmentSpecularScale,ExposureCompensation,FogColor,FogEnd,FogStart,GeographicLatitude,GlobalShadows,LightAttenuationMode,LightingStyle,OutdoorAmbient,PrioritizeLightingQuality,ShadowSoftness,TimeOfDay
LineForce:Constraint:ApplyAtCenterOfMass,InverseSquareLaw,Magnitude,MaxForce,ReactionForceEnabled
LineHandleAdornment:HandleAdornment:Length,Thickness
LinearVelocity:Constraint:ForceLimitMode,ForceLimitsEnabled,LineDirection,LineVelocity,MaxAxesForce,MaxForce,MaxPlanarAxesForce,PlaneVelocity,PrimaryTangentAxis,ReactionForceEnabled,RelativeTo,SecondaryTangentAxis,VectorVelocity,VelocityConstraintMode
LocalScript:Script:
LocalizationService:Instance:
LocalizationTable:Instance:SourceLocaleId
LuaSourceContainer:Instance:
MakeupDescription:Instance:AssetId,Instance,MakeupType,Order
ManualGlue:ManualSurfaceJointInstance:
ManualSurfaceJointInstance:JointInstance:
ManualWeld:ManualSurfaceJointInstance:
MarkerCurve:Instance:
MarketplaceService:Instance:
MaterialService:Instance:
MaterialVariant:Instance:AlphaMode,BaseMaterial,CustomPhysicalProperties,EmissiveStrength,EmissiveTint,MaterialPattern,StudsPerTile
MemoryStoreService:Instance:
MeshPart:TriangleMeshPart:DoubleSided,MeshId,RenderFidelity,TextureID
Message:Instance:Text
Model:PVInstance:LevelOfDetail,ModelStreamingMode,PrimaryPart,WorldPivot
ModuleScript:LuaSourceContainer:Source
Motor:JointInstance:CurrentAngle,DesiredAngle,MaxVelocity
Motor6D:Motor:
MotorFeature:Feature:
NavigationGenerator:Instance:CFrame,Enabled,GenerationScope,Position,Radius,WorldCFrame,WorldPosition
NavigationLink:Instance:Bidirectional,EndAttachment,Label,StartAttachment,TraversalType
NavigationMeshConfiguration:Instance:AgentHeight,AgentMaxSlopeAngle,AgentMaxStepHeight,AgentRadius,SupportedMaterials
NavigationModifier:Instance:ClearanceScale,Label,Mode
NegateOperation:PartOperation:
NoCollisionConstraint:Instance:Enabled,Part0,Part1
Noise:Instance:
NonReplicatedCSGDictionaryService:FlyweightService:
NumberPose:PoseBase:Value
NumberValue:ValueBase:Value
Object::
ObjectValue:ValueBase:Value
OperationGraph:Instance:
PVAdornment:GuiBase3d:Adornee
PVInstance:Instance:
PackageLink:Instance:DefaultName,SerializedDefaultAttributes,VersionNumber
Pants:Clothing:PantsTemplate
ParabolaAdornment:PVAdornment:
Part:FormFactorPart:Shape
PartAdornment:GuiBase3d:Adornee
PartOperation:TriangleMeshPart:RenderFidelity,SmoothingAngle,TriangleCount,UsePartColor
PartOperationAsset:Instance:
ParticleEmitter:Instance:Acceleration,AlphaErosion,BaseWarpStrength,Brightness,Color,DetailEnabled,DetailRotSpeed,DetailRotation,DetailScrollSpeedX,DetailScrollSpeedY,DetailSize,DetailSquash,DetailWarpStrength,Drag,EmissionDirection,Enabled,FlipbookBlendFrames,FlipbookFramerate,FlipbookIncompatible,FlipbookLayout,FlipbookMode,FlipbookSizeX,FlipbookSizeY,FlipbookStartRandom,Lifetime,LightEmission,LightInfluence,LockedToPart,Orientation,Rate,RotSpeed,Rotation,Shape,ShapeInOut,ShapePartial,ShapeStyle,Size,Speed,SpreadAngle,Squash,Texture,TimeScale,Transparency,VelocityInheritance,WarpEnabled,WarpRotSpeed,WarpRotation,WarpScrollSpeedX,WarpScrollSpeedY,WarpSize,WarpSquash,WindAffectsDrag,ZOffset
ParticleEmitter2D:Instance:Acceleration,AlphaErosion,BaseWarpStrength,Blend,Brightness,Color,DetailEnabled,DetailRotSpeed,DetailRotation,DetailScrollSpeedX,DetailScrollSpeedY,DetailSize,DetailSquash,DetailWarpStrength,Drag,EmissionAngle,EmissionMode,EmissionOffset,EmissionSpread,Enabled,FlipbookBlendFrames,FlipbookFramerate,FlipbookLayout,FlipbookMode,FlipbookSizeX,FlipbookSizeY,FlipbookStartRandom,Lifetime,LightInfluence,LockedToParent,Rate,RotSpeed,Rotation,Size,Speed,SpreadAngle,Squash,TimeScale,Transparency,WarpEnabled,WarpRotSpeed,WarpRotation,WarpScrollSpeedX,WarpScrollSpeedY,WarpSize,WarpSquash,ZIndex
Path2D:GuiBase:Closed,Color3,Thickness,Visible,ZIndex
Path3D:Instance:
PathfindingLink:Instance:Attachment0,Attachment1,IsBidirectional,Label
PathfindingModifier:Instance:Label,PassThrough
PathfindingService:Instance:
PhysicsActivitySensor:SensorBase:Position,Size
PhysicsService:Instance:
PitchShiftSoundEffect:SoundEffect:Octave
Plane:PlaneConstraint:
PlaneConstraint:Constraint:
Player:Instance:AutoJumpEnabled,CameraMaxZoomDistance,CameraMinZoomDistance,CameraMode,CanLoadCharacterAppearance,Character,DevCameraOcclusionMode,DevComputerCameraMode,DevComputerMovementMode,DevEnableMouseLock,DevTouchCameraMode,DevTouchMovementMode,DisplayName,FrustumStreaming,HealthDisplayDistance,NameDisplayDistance,Neutral,ReplicationFocus,RespawnLocation,Team,TeamColor,UserId
PlayerGui:BasePlayerGui:ScreenOrientation,SelectionImageObject
PlayerRole:Instance:Color,Priority,Text
PlayerScripts:Instance:
Players:Instance:BanningEnabled,CharacterAutoLoads,RespawnTime,UseStrafingAnimations
PointLight:Light:Range
Pose:PoseBase:CFrame
PoseBase:Instance:EasingDirection,EasingStyle,Weight
PostEffect:Instance:Enabled
PrismaticConstraint:SlidingBallConstraint:
ProceduralModel:Model:Generator,Size
ProximityPrompt:Instance:ActionText,ClickablePrompt,CollisionGroup,Enabled,Exclusivity,GamepadKeyCode,HoldDuration,KeyboardKeyCode,MaxActivationDistance,MaxIndicatorDistance,ObjectText,RequiresLineOfSight,Style,UIOffset
ProximityPromptService:Instance:Enabled,MaxIndicatorsVisible,MaxPromptsVisible
PyramidHandleAdornment:HandleAdornment:DoubleSided,Height,Shading,Sides,Size
RTAnimationTracker:Instance:
RayValue:ValueBase:Value
RealtimeMedia:Instance:
ReflectionMetadata:Instance:
ReflectionMetadataCallbacks:Instance:
ReflectionMetadataClass:ReflectionMetadataItem:ExplorerImageIndex,ExplorerOrder,Insertable,PreferredParent
ReflectionMetadataClasses:Instance:
ReflectionMetadataEnum:ReflectionMetadataItem:
ReflectionMetadataEnumItem:ReflectionMetadataItem:
ReflectionMetadataEnums:Instance:
ReflectionMetadataEvents:Instance:
ReflectionMetadataFunctions:Instance:
ReflectionMetadataItem:Instance:Browsable,ClassCategory,ClientOnly,Constraint,Deprecated,EditingDisabled,EditorType,FFlag,IsBackend,PropertyOrder,ScriptContext,ServerOnly,SliderScaling,UIMaximum,UIMinimum,UINumTicks
ReflectionMetadataMember:ReflectionMetadataItem:
ReflectionMetadataProperties:Instance:
ReflectionMetadataYieldFunctions:Instance:
RelativeGui:GuiObject:
RemoteEvent:BaseRemoteEvent:
RemoteFunction:Instance:
ReplicatedFirst:Instance:
ReplicatedStorage:Instance:
ReverbSoundEffect:SoundEffect:DecayTime,Density,Diffusion,DryLevel,WetLevel
RigidConstraint:Constraint:
RobloxReplicatedStorage:Instance:
RocketPropulsion:BodyMover:CartoonFactor,MaxSpeed,MaxThrust,MaxTorque,Target,TargetOffset,TargetRadius,ThrustD,ThrustP,TurnD,TurnP
RodConstraint:Constraint:Length,LimitAngle0,LimitAngle1,LimitsEnabled,Thickness
RopeConstraint:Constraint:Length,Restitution,Thickness,WinchEnabled,WinchForce,WinchResponsiveness,WinchSpeed,WinchTarget
Rotate:JointInstance:
RotateP:DynamicRotate:
RotateV:DynamicRotate:
RotationCurve:Instance:
RunService:Instance:RunState
ScreenGui:LayerCollector:ClipToDeviceSafeArea,DisplayOrder,IgnoreGuiInset,SafeAreaCompatibility,ScreenInsets
Script:BaseScript:Source
ScrollingFrame:GuiObject:AbsoluteCanvasSize,AutomaticCanvasSize,BottomImage,CanvasPosition,CanvasSize,ElasticBehavior,HorizontalScrollBarInset,MidImage,ScrollBarImageColor3,ScrollBarImageTransparency,ScrollBarThickness,ScrollingDirection,ScrollingEnabled,TopImage,VerticalScrollBarInset,VerticalScrollBarPosition
Seat:Part:Disabled,Occupant
SelectionBox:InstanceAdornment:LineThickness,SurfaceColor3,SurfaceTransparency
SelectionLasso:GuiBase3d:Humanoid
SelectionPartLasso:SelectionLasso:Part
SelectionPointLasso:SelectionLasso:Point
SelectionSphere:PVAdornment:SurfaceColor3,SurfaceTransparency
SensorBase:Instance:UpdateType
Shirt:Clothing:ShirtTemplate
ShirtGraphic:CharacterAppearance:Color3,Graphic
SkateboardController:Controller:
SkateboardPlatform:Part:Steer,StickyWheels,Throttle
Skin:CharacterAppearance:SkinColor
Sky:Instance:CelestialBodiesShown,MoonAngularSize,MoonTextureId,SkyboxBk,SkyboxDn,SkyboxFt,SkyboxLf,SkyboxOrientation,SkyboxRt,SkyboxUp,StarCount,SunAngularSize,SunTextureId
SlidingBallConstraint:Constraint:ActuatorType,LimitsEnabled,LinearResponsiveness,LowerLimit,MotorMaxAcceleration,MotorMaxForce,Restitution,ServoMaxForce,Size,Speed,TargetPosition,UpperLimit,Velocity
Smoke:Instance:Color,Enabled,Opacity,RiseVelocity,Size,TimeScale
Snap:JointInstance:
Sound:Instance:AcousticSimulationEnabled,LoopRegion,Looped,PlayOnRemove,PlaybackRegion,PlaybackRegionsEnabled,PlaybackSpeed,Playing,RollOffMaxDistance,RollOffMinDistance,RollOffMode,SoundGroup,SoundId,TimeLength,TimePosition,Volume
SoundEffect:Instance:Enabled,Priority
SoundGroup:Instance:Volume
SoundService:Instance:AcousticSimulationEnabled,AmbientReverb,CharacterSoundsUseNewApi,DefaultListenerLocation,DiffractionEnabled,DistanceFactor,DopplerScale,ListenerCFrame,ListenerObject,ListenerType,OcclusionEnabled,RespectFilteringEnabled,ReverbEnabled,RolloffScale
Sparkles:Instance:Enabled,SparkleColor,TimeScale
SpawnLocation:Part:AllowTeamChangeOnTouch,Duration,Enabled,Neutral,TeamColor
SpecialMesh:FileMesh:MeshType
SphereHandleAdornment:HandleAdornment:DoubleSided,Radius,Shading
SpotLight:Light:Angle,Face,Range
SpringConstraint:Constraint:Coils,Damping,FreeLength,LimitsEnabled,MaxForce,MaxLength,MinLength,Radius,Stiffness,Thickness
StandalonePluginScripts:Instance:
StarterCharacterScripts:StarterPlayerScripts:
StarterGear:Instance:
StarterGui:BasePlayerGui:InteractionMode,ScreenOrientation,ShowDevelopmentGui,VirtualCursorMode
StarterPack:Instance:
StarterPlayer:Instance:AutoJumpEnabled,CameraMaxZoomDistance,CameraMinZoomDistance,CameraMode,CharacterBreakJointsOnDeath,CharacterJumpHeight,CharacterJumpPower,CharacterMaxSlopeAngle,CharacterUseJumpPower,CharacterWalkSpeed,ClassicDeath,CreateDefaultPlayerModule,DevCameraOcclusionMode,DevComputerCameraMovementMode,DevComputerMovementMode,DevTouchCameraMovementMode,DevTouchMovementMode,EnableMouseLockOption,HealthDisplayDistance,LoadCharacterAppearance,LuaCharacterController,NameDisplayDistance,PlaceAvatarRules,UserEmotesEnabled
StarterPlayerScripts:Instance:
StateMachineDefinition:Instance:
StateMachineTransitionDefinition:Instance:From,Priority,To,TransitionId
Status:Model:
StringValue:ValueBase:Value
StyleBase:Instance:
StyleDerive:Instance:Priority,StyleSheet
StyleLink:Instance:StyleSheet
StyleQuery:Instance:
StyleRule:StyleBase:Priority,Selector
StyleSheet:StyleBase:
SunRaysEffect:PostEffect:Intensity,Spread
SurfaceAppearance:Instance:AlphaMode,Color,EmissiveStrength,EmissiveTint,ResampleMode,SurfaceSlot
SurfaceGui:SurfaceGuiBase:AlwaysOnTop,Brightness,CanvasSize,ClipsDescendants,LightInfluence,MaxDistance,PixelsPerStud,SizingMode,ToolPunchThroughDistance,ZOffset
SurfaceGuiBase:LayerCollector:Active,Adornee,Face
SurfaceLight:Light:Angle,Face,Range
SurfaceSelection:PartAdornment:TargetSurface
SwimController:ControllerBase:AccelerationTime,PitchMaxTorque,PitchSpeedFactor,RollMaxTorque,RollSpeedFactor
Team:Instance:AutoAssignable,TeamColor
Teams:Instance:
TeleportOptions:Instance:ForcePublicServer,ReservedServerId,ServerInstanceId,VipServerId
TeleportService:Instance:
Terrain:BasePart:Decoration,GrassLength,WaterColor,WaterReflectance,WaterTransparency,WaterWaveSize,WaterWaveSpeed
TerrainDetail:Instance:EmissiveStrength,EmissiveTint,Face,MaterialPattern,StudsPerTile
TerrainRegion:Instance:
TextBox:GuiObject:ClearTextOnFocus,CursorPosition,FontFace,LineHeight,MaxVisibleGraphemes,MultiLine,OpenTypeFeatures,PlaceholderColor3,PlaceholderText,RichText,SelectionStart,ShowNativeInput,Text,TextColor3,TextDirection,TextEditable,TextScaled,TextSize,TextStrokeColor3,TextStrokeTransparency,TextTransparency,TextTruncate,TextWrapped,TextXAlignment,TextYAlignment
TextButton:GuiButton:FontFace,LineHeight,MaxVisibleGraphemes,OpenTypeFeatures,RichText,Text,TextColor3,TextDirection,TextScaled,TextSize,TextStrokeColor3,TextStrokeTransparency,TextTransparency,TextTruncate,TextWrapped,TextXAlignment,TextYAlignment
TextChannel:Instance:AddPlayersOnJoin
TextChannelWindow:GuiObject:FontFace,ShowAvatars,Target,UseDefaultFont
TextChatCommand:Instance:AutocompleteVisible,DeliverMessage,Enabled,MatchMode,PrimaryAlias,SecondaryAlias
TextChatConfigurations:Instance:
TextChatMessageProperties:Instance:PrefixText,Text,Translation
TextChatService:Instance:ChatTranslationEnabled,ChatVersion,CreateDefaultCommands,CreateDefaultTextChannels
TextDocument:Instance:
TextGenerator:Instance:Seed,SystemPrompt,Temperature,TopP
TextLabel:GuiLabel:FontFace,LineHeight,MaxVisibleGraphemes,OpenTypeFeatures,RichText,Text,TextColor3,TextDirection,TextScaled,TextSize,TextStrokeColor3,TextStrokeTransparency,TextTransparency,TextTruncate,TextWrapped,TextXAlignment,TextYAlignment
TextSource:Instance:CanSend
Texture:Decal:OffsetStudsU,OffsetStudsV,StudsPerTileU,StudsPerTileV
Tool:BackpackItem:CanBeDropped,Enabled,Grip,ManualActivationOnly,RequiresHandle,ToolTip
Torque:Constraint:RelativeTo,Torque
TorsionSpringConstraint:Constraint:Coils,Damping,LimitsEnabled,MaxAngle,MaxTorque,Radius,Restitution,Stiffness
TouchTransmitter:Instance:
TrackerStreamAnimation:Instance:
Trail:Instance:Attachment0,Attachment1,Brightness,Color,Enabled,FaceCamera,Lifetime,LightEmission,LightInfluence,MaxLength,MinLength,Texture,TextureLength,TextureMode,Transparency,WidthScale
TremoloSoundEffect:SoundEffect:Depth,Duty,Frequency
TriangleMeshPart:BasePart:CollisionFidelity,CollisionPrecision,FluidFidelity
TrussPart:BasePart:Style
Tween:TweenBase:
TweenBase:Instance:
TweenService:Instance:
UIAspectRatioConstraint:UIConstraint:AspectRatio,AspectType,DominantAxis
UIBase:Instance:
UIBlur:UIComponent:Color,Enabled,Strength,Transparency
UIComponent:UIBase:
UIConstraint:UIComponent:
UICorner:UIComponent:BottomLeftRadius,BottomRightRadius,CornerRadius,TopLeftRadius,TopRightRadius
UIDragDetector:UIComponent:ActivatedCursorIcon,BoundingBehavior,BoundingUI,CursorIcon,DragAxis,DragRelativity,DragRotation,DragSpace,DragStyle,DragUDim2,Enabled,MaxDragAngle,MaxDragTranslation,MinDragAngle,MinDragTranslation,ReferenceUIInstance,ResponseStyle,Selectable,SelectionModeDragSpeed,SelectionModeRotateSpeed,UIDragSpeedAxisMapping
UIFlexItem:UIComponent:FlexMode,GrowRatio,ItemLineAlignment,ShrinkRatio
UIGradient:UIComponent:Color,Enabled,Offset,Rotation,Scale,TileMode,Transparency,Type
UIGridLayout:UIGridStyleLayout:CellPadding,CellSize,FillDirectionMaxCells,StartCorner
UIGridStyleLayout:UILayout:FillDirection,HorizontalAlignment,SortOrder,VerticalAlignment
UILayout:UIComponent:
UIListLayout:UIGridStyleLayout:HorizontalFlex,ItemLineAlignment,Padding,VerticalFlex,Wraps
UIPadding:UIComponent:PaddingBottom,PaddingLeft,PaddingRight,PaddingTop
UIPageLayout:UIGridStyleLayout:Animated,Circular,CurrentPage,EasingDirection,EasingStyle,GamepadInputEnabled,Padding,ScrollWheelInputEnabled,TouchInputEnabled,TweenTime
UIScale:UIComponent:Scale
UIShadow:UIComponent:BlurRadius,Color,Enabled,Inset,Mode,Offset,ShowBehindParent,Spread,Transparency,ZIndex
UISizeConstraint:UIConstraint:MaxSize,MinSize
UIStroke:UIComponent:ApplyStrokeMode,BorderOffset,BorderStrokePosition,Color,Enabled,LineJoinMode,StrokeSizingMode,Thickness,Transparency,ZIndex
UITableLayout:UIGridStyleLayout:FillEmptySpaceColumns,FillEmptySpaceRows,MajorAxis,Padding
UITextSizeConstraint:UIConstraint:MaxTextSize,MinTextSize
UnionOperation:PartOperation:
UniversalConstraint:Constraint:LimitsEnabled,MaxAngle,Radius,Restitution
UnreliableRemoteEvent:BaseRemoteEvent:
UserInputService:Instance:MouseBehavior,MouseDeltaSensitivity,MouseIcon,MouseIconEnabled
ValueBase:Instance:
ValueCurve:Instance:
Vector3Curve:Instance:
Vector3Value:ValueBase:Value
VectorForce:Constraint:ApplyAtCenterOfMass,Force,RelativeTo
VehicleController:Controller:
VehicleSeat:BasePart:Disabled,HeadsUpDisplay,MaxSpeed,Occupant,Steer,SteerFloat,Throttle,ThrottleFloat,Torque,TurnSpeed
VelocityMotor:JointInstance:CurrentAngle,DesiredAngle,Hole,MaxVelocity
VideoDeviceInput:Instance:Active,CameraId,CaptureQuality
VideoDisplay:GuiObject:ResampleMode,ScaleType,TileSize,VideoColor3,VideoRectOffset,VideoRectSize,VideoTransparency
VideoFrame:GuiObject:Looped,Playing,RollOffMaxDistance,RollOffMinDistance,RollOffMode,TimeLength,TimePosition,Video,Volume
VideoPlayer:Instance:Looping,PlaybackSpeed,TimeLength,TimePosition,Volume
ViewportCamera:Camera:
ViewportFrame:GuiObject:Ambient,CurrentCamera,ImageColor3,ImageTransparency,LightColor,LightDirection
VirtualInputManager:Instance:
VisualizationMode:Instance:
VisualizationModeCategory:Instance:
VoiceChatService:Instance:DefaultDistanceAttenuation,EnableDefaultVoice,UseAudioApi
WedgePart:FormFactorPart:
Weld:JointInstance:
WeldConstraint:Instance:Enabled,Part0,Part1
Wire:Instance:SourceInstance,SourceName,TargetInstance,TargetName
WireframeHandleAdornment:HandleAdornment:Scale,Thickness
Workspace:WorldRoot:AirDensity,AirTurbulenceIntensity,AllowThirdPartySales,AuthorityMode,ClientAnimatorThrottling,CurrentCamera,FallHeightEnabled,FallenPartsDestroyHeight,GlobalWind,Gravity,InsertPoint,LuauTypeCheckMode,NextGenerationPhysicsSolver,PredictiveStreamingMode,ReplicationFrequency,ReplicationThroughput,Retargeting,StreamOutBehavior,StreamingAdaptiveRadius,StreamingEnabled,StreamingIntegrityMode,StreamingMinRadius,StreamingTargetRadius
WorkspaceAnnotation:Annotation:
WorldModel:WorldRoot:UseWorkspaceCollisionGroups
WorldRoot:Model:
WrapDeformer:BaseWrap:
WrapLayer:BaseWrap:AutoSkin,BindOffset,Enabled,Order,ReferenceMeshId,ReferenceOrigin,TargetShaping
WrapTarget:BaseWrap:
WrapTextureTransfer:Instance:UVMaxBound,UVMinBound
]]

--------------------------------------------------------------------------------
-- start
--------------------------------------------------------------------------------

expose("GameDumper", Dumper)
expose("DumpGame", run)

-- A script that loads this file and calls DumpGame() by itself sets getgenv().GameDumperManual = true before.
-- That counts for one load, so a person who pastes the file later still gets a dump
if sharedTable().GameDumperManual then
	sharedTable().GameDumperManual = nil
else
	run()
end

return Dumper
