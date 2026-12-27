--!nocheck
--[[
	Turns a dump into a place file that Roblox Studio can open.

		lune run tools/to_place.luau "<dump folder>" [file.rbxl]

	Without a file name it writes place.rbxl into the dump folder. Works with dumps of version 1.0 too.
	Needs data/nodes.ndjson (SaveJSON = true). Scripts get the text from scripts/.
	Players, their screens and Roblox's own services are left out, and so is Terrain: it is not in a dump.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")

-- the services a place file holds
local SERVICES = {
	Workspace = true, Lighting = true, MaterialService = true, ReplicatedFirst = true, ReplicatedStorage = true, StarterGui = true,
	StarterPack = true, StarterPlayer = true, SoundService = true, Teams = true, TextChatService = true,
}

local function stop(text)
	print(text)
	process.exit(1)
end

local folder = process.args[1]
if not folder then
	stop("usage: lune run tools/to_place.luau \"<dump folder>\" [file.rbxl]")
end
folder = folder:gsub("[\\/]+$", "")
local output = process.args[2] or folder .. "/place.rbxl"
if not fs.isFile(folder .. "/data/nodes.ndjson") then
	stop("There is no data/nodes.ndjson in " .. folder .. ".\nGive the folder of one dump. The dump has to be made with SaveJSON = true.")
end

-- id -> name of the file with its source
local sources = {}
for _, name in fs.isDir(folder .. "/scripts") and fs.readDir(folder .. "/scripts") or {} do
	local id = name:match("^(%d+)_.*%.lua$")
	if id then
		sources[tonumber(id)] = name
	end
end

--------------------------------------------------------------------------------
-- values. The dump holds them as Luau source: Vector3.new(1, 2, 3)
--------------------------------------------------------------------------------

local values = { made = 0, refused = {}, refusedCount = 0, unreadable = 0 }
local references = {} -- { object, property, id }, set when every object is there

local ENV = {
	math = { huge = math.huge },
	Content = { fromUri = function(uri)
		return uri
	end },
	resolve = function(id)
		return { reference = id }
	end,
}
for _, name in {
	"Axes", "BrickColor", "CFrame", "Color3", "ColorSequence", "ColorSequenceKeypoint", "Enum", "Faces", "Font", "NumberRange",
	"NumberSequence", "NumberSequenceKeypoint", "PhysicalProperties", "Ray", "Rect", "Region3", "UDim", "UDim2", "Vector2",
	"Vector2int16", "Vector3", "Vector3int16",
} do
	ENV[name] = roblox[name]
end

local function set(inst, name, value)
	if name == "Font" and typeof(value) == "EnumItem" then -- place files only know the newer property
		local ok, font = pcall(roblox.Font.fromEnum, value)
		if not ok then
			return
		end
		name, value = "FontFace", font
	end
	if pcall(function()
		inst[name] = value
	end) then
		values.made += 1
	else
		local key = inst.ClassName .. "." .. name
		values.refused[key] = (values.refused[key] or 0) + 1
		values.refusedCount += 1
	end
end

-- waiting: { object, name, isAttribute }, with its expression at the same place in expressions
local waiting, expressions = {}, {}

local function evaluate(list)
	local source = "return {" .. table.concat(list, ",") .. "}"
	return luau.load(luau.compile(source, { optimizationLevel = 0 }), { environment = ENV, injectGlobals = false })()
end

local function setWaiting()
	local ok, results = pcall(evaluate, expressions)
	if not ok then -- one of them is broken: one by one
		results = {}
		for i, expression in expressions do
			local okOne, result = pcall(evaluate, { expression })
			if okOne then
				results[i] = result[1]
			else
				values.unreadable += 1
			end
		end
	end
	for i, entry in waiting do
		local inst, name, isAttribute, value = entry[1], entry[2], entry[3], results[i]
		if type(value) == "table" and value.reference then
			table.insert(references, { inst, name, value.reference })
		elseif value ~= nil and isAttribute then
			pcall(inst.SetAttribute, inst, name, value)
		elseif value ~= nil then
			set(inst, name, value)
		end
	end
	table.clear(waiting)
	table.clear(expressions)
end

local function later(inst, name, expression, isAttribute)
	table.insert(waiting, { inst, name, isAttribute })
	table.insert(expressions, expression)
end

--------------------------------------------------------------------------------
-- objects, parents come first in the file
--------------------------------------------------------------------------------

local place = roblox.Instance.new("DataModel")
local objects = {} -- id -> object
local lastAt = {} -- path -> id of the last object there, for dumps without ParentId
local built, scripts, standIns, missing = 0, 0, {}, 0

local function create(record, parent)
	if record.ClassName == "Terrain" then
		return nil -- a dump has no voxels
	end
	local ok, inst = pcall(roblox.Instance.new, record.ClassName)
	if not ok then
		-- a class that a place file cannot hold. A folder in its place keeps what is inside it
		standIns[record.ClassName] = (standIns[record.ClassName] or 0) + 1
		inst = roblox.Instance.new("Folder")
	end
	inst.Name = record.Name
	inst.Parent = parent
	built += 1
	return inst, ok
end

local function add(record)
	local path, inst, known = record.Path, nil, true
	local depth = #path
	if depth == 1 then
		if not SERVICES[record.ClassName] then
			return
		end
		inst = place:GetService(record.ClassName)
	else
		local parentId = record.ParentId or lastAt[table.concat(path, "\0", 1, depth - 1)]
		local parent = objects[parentId]
		if not parent then
			return
		end
		inst, known = create(record, parent)
		if not inst then
			return
		end
	end
	objects[record.Id] = inst
	if not known then
		return
	end

	-- the properties of a service belong to the game that runs, only the map settings are worth keeping
	if depth > 1 or record.ClassName == "Lighting" or record.ClassName == "Workspace" then
		for name, expression in record.Props do
			if name ~= "Name" and name ~= "Parent" and expression ~= "nil" then
				later(inst, name, expression, false)
			end
		end
	end
	if sources[record.Id] and inst:IsA("LuaSourceContainer") then
		inst.Source = fs.readFile(folder .. "/scripts/" .. sources[record.Id])
		scripts += 1
	end
	for name, value in record.Attributes or {} do
		pcall(inst.SetAttribute, inst, name, value)
	end
	for name, expression in record.AttributeValues or {} do
		later(inst, name, expression, true)
	end
	for _, tag in record.Tags or {} do
		inst:AddTag(tag)
	end
end

local began = os.clock()
local text = fs.readFile(folder .. "/data/nodes.ndjson")
local from = 1
while from <= #text do
	local to = text:find("\n", from, true) or #text + 1
	local ok, record = pcall(serde.decode, "json", text:sub(from, to - 1))
	from = to + 1
	if ok and type(record) == "table" and record.Id and record.Path then
		add(record)
		if not record.ParentId then
			lastAt[table.concat(record.Path, "\0")] = record.Id
		end
	elseif to - from > 0 then
		missing += 1
	end
	if #expressions > 20000 then
		setWaiting()
	end
end
setWaiting()
local kept = 0
for _, reference in references do
	local target = objects[reference[3]]
	if target then
		kept += 1
		set(reference[1], reference[2], target)
	end
end

if built == 0 then
	stop("There is no object of the map in this dump.")
end
fs.writeFile(output, roblox.serializePlace(place))

--------------------------------------------------------------------------------
-- what came out
--------------------------------------------------------------------------------

local again = 0
for _ in roblox.deserializePlace(fs.readFile(output)):GetDescendants() do
	again += 1
end

local function most(counts)
	local names = {}
	for name in counts do
		table.insert(names, name)
	end
	table.sort(names, function(a, b)
		return counts[a] > counts[b] or (counts[a] == counts[b] and a < b)
	end)
	for i, name in names do
		names[i] = name .. " " .. counts[name]
	end
	return table.concat(names, ", ", 1, math.min(#names, 12)) .. (#names > 12 and ", ..." or "")
end

print(string.format("%d objects, %d of them scripts with their source, %d properties, %d of %d references", built, scripts, values.made, kept, #references))
if next(standIns) then
	print("folders in place of classes that a place file cannot hold: " .. most(standIns))
end
if values.refusedCount > 0 then
	print(string.format("%d properties are not saved in a place file: %s", values.refusedCount, most(values.refused)))
end
if values.unreadable > 0 or missing > 0 then
	print(string.format("%d values and %d lines of the dump could not be read", values.unreadable, missing))
end
print(string.format("wrote %s in %.1f s, read back %d objects", output, os.clock() - began, again))
