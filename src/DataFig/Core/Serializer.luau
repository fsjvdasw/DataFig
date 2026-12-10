--!strict

--[=[
	@class Serializer
	Turns a data table into a string and back again. DataStores cannot store
	`Vector3`, `CFrame`, `Color3`, `Enum`, `DateTime` or `UDim2` values, so DataFig
	writes them as tagged text and rebuilds them on load.

	Table keys must be strings or numbers. Instances, functions and threads are not
	data and cause a clear error.
]=]
local Serializer = {}

local MAX_SAFE_COUNT = 2000000

local function writeNumber(value: number): string
	if value ~= value then
		return "dnan;"
	end
	if value == math.huge then
		return "dinf;"
	end
	if value == -math.huge then
		return "d-inf;"
	end
	return "d" .. string.format("%.17g", value) .. ";"
end

local function writeString(value: string): string
	return "s" .. #value .. ":" .. value
end

local function writeRaw(tag: string, parts: { string }): string
	return tag .. table.concat(parts)
end

local function countKeys(value: any): number
	local count = 0
	for _ in value do
		count += 1
	end
	return count
end

local function isArray(value: any, count: number): boolean
	for index = 1, count do
		if value[index] == nil then
			return false
		end
	end
	return true
end

local encodeValue: (any, { [any]: boolean }) -> string

local function encodeTable(value: any, seen: { [any]: boolean }): string
	if seen[value] then
		error("DataFig.Serializer: the table has a loop and cannot be saved", 0)
	end
	seen[value] = true

	local count = countKeys(value)
	local parts: { string } = {}

	if isArray(value, count) then
		for index = 1, count do
			table.insert(parts, encodeValue(value[index], seen))
		end
		seen[value] = nil
		return "a" .. count .. ":" .. table.concat(parts)
	end

	for key, item in value do
		table.insert(parts, encodeValue(key, seen))
		table.insert(parts, encodeValue(item, seen))
	end

	seen[value] = nil
	return "m" .. count .. ":" .. table.concat(parts)
end

encodeValue = function(value: any, seen: { [any]: boolean }): string
	local valueType = typeof(value)

	if valueType == "nil" then
		return "n"
	elseif valueType == "boolean" then
		return if value then "t" else "f"
	elseif valueType == "number" then
		return writeNumber(value)
	elseif valueType == "string" then
		return writeString(value)
	elseif valueType == "table" then
		return encodeTable(value, seen)
	elseif valueType == "Vector2" then
		return writeRaw("V2", { writeNumber(value.X), writeNumber(value.Y) })
	elseif valueType == "Vector3" then
		return writeRaw("V3", { writeNumber(value.X), writeNumber(value.Y), writeNumber(value.Z) })
	elseif valueType == "CFrame" then
		local components = { value:GetComponents() }
		local parts: { string } = {}
		for index = 1, 12 do
			parts[index] = writeNumber(components[index])
		end
		return writeRaw("CF", parts)
	elseif valueType == "Color3" then
		return writeRaw("C3", { writeNumber(value.R), writeNumber(value.G), writeNumber(value.B) })
	elseif valueType == "BrickColor" then
		return writeRaw("BC", { writeString(value.Name) })
	elseif valueType == "UDim" then
		return writeRaw("UD", { writeNumber(value.Scale), writeNumber(value.Offset) })
	elseif valueType == "UDim2" then
		return writeRaw("U2", {
			writeNumber(value.X.Scale),
			writeNumber(value.X.Offset),
			writeNumber(value.Y.Scale),
			writeNumber(value.Y.Offset),
		})
	elseif valueType == "Rect" then
		return writeRaw("RC", {
			writeNumber(value.Min.X),
			writeNumber(value.Min.Y),
			writeNumber(value.Max.X),
			writeNumber(value.Max.Y),
		})
	elseif valueType == "EnumItem" then
		return writeRaw("EN", { writeString(value.EnumType.Name), writeString(value.Name) })
	elseif valueType == "DateTime" then
		return writeRaw("DT", { writeNumber(value.UnixTimestampMillis) })
	elseif valueType == "NumberRange" then
		return writeRaw("NR", { writeNumber(value.Min), writeNumber(value.Max) })
	elseif valueType == "NumberSequence" then
		local keypoints = value.Keypoints
		local parts: { string } = {}
		for index, keypoint in keypoints do
			parts[index] = writeRaw("", {
				writeNumber(keypoint.Time),
				writeNumber(keypoint.Value),
				writeNumber(keypoint.Envelope),
			})
		end
		return writeRaw("NS", { #keypoints .. ":", table.concat(parts) })
	elseif valueType == "ColorSequence" then
		local keypoints = value.Keypoints
		local parts: { string } = {}
		for index, keypoint in keypoints do
			parts[index] = writeRaw("", {
				writeNumber(keypoint.Time),
				writeNumber(keypoint.Value.R),
				writeNumber(keypoint.Value.G),
				writeNumber(keypoint.Value.B),
			})
		end
		return writeRaw("CS", { #keypoints .. ":", table.concat(parts) })
	end

	error(`DataFig.Serializer: the type "{valueType}" cannot be saved`, 0)
end

local ReaderClass = {} :: any
ReaderClass.__index = ReaderClass

type Reader = {
	_text: string,
	_index: number,
	_next: (Reader) -> string,
	_chunk: (Reader, string) -> string,
	_number: (Reader) -> number,
	_string: (Reader) -> string,
	_typedNumber: (Reader) -> number,
	_typedString: (Reader) -> string,
	_value: (Reader) -> any,
}

function ReaderClass.new(text: string): Reader
	return setmetatable({ _text = text, _index = 1 }, ReaderClass) :: any
end

function ReaderClass:_next(): string
	local character = string.sub(self._text, self._index, self._index)
	if character == "" then
		error("DataFig.Serializer: the payload ended before it was complete", 0)
	end
	self._index += 1
	return character
end

function ReaderClass:_chunk(delimiter: string): string
	local found = string.find(self._text, delimiter, self._index, true)
	if not found then
		error("DataFig.Serializer: the payload is damaged", 0)
	end
	local value = string.sub(self._text, self._index, found - 1)
	self._index = found + 1
	return value
end

function ReaderClass:_number(): number
	local raw = self:_chunk(";")
	if raw == "nan" then
		return 0 / 0
	elseif raw == "inf" then
		return math.huge
	elseif raw == "-inf" then
		return -math.huge
	end
	local value = tonumber(raw)
	if value == nil then
		error(`DataFig.Serializer: "{raw}" is not a number`, 0)
	end
	return value
end

function ReaderClass:_string(): string
	local length = tonumber(self:_chunk(":"))
	if length == nil or length < 0 or length > MAX_SAFE_COUNT then
		error("DataFig.Serializer: the string length is not valid", 0)
	end
	local value = string.sub(self._text, self._index, self._index + length - 1)
	self._index += length
	return value
end

function ReaderClass:_typedNumber(): number
	if self:_next() ~= "d" then
		error("DataFig.Serializer: a number was expected", 0)
	end
	return self:_number()
end

function ReaderClass:_typedString(): string
	if self:_next() ~= "s" then
		error("DataFig.Serializer: a string was expected", 0)
	end
	return self:_string()
end

function ReaderClass:_count(): number
	local count = tonumber(self:_chunk(":"))
	if count == nil or count < 0 or count > MAX_SAFE_COUNT then
		error("DataFig.Serializer: the table size is not valid", 0)
	end
	return count
end

function ReaderClass:_value(): any
	local tag = self:_next()

	if tag == "n" then
		return nil
	elseif tag == "t" then
		return true
	elseif tag == "f" then
		return false
	elseif tag == "d" then
		return self:_number()
	elseif tag == "s" then
		return self:_string()
	elseif tag == "a" then
		local count = self:_count()
		local array = table.create(count)
		for index = 1, count do
			array[index] = self:_value()
		end
		return array
	elseif tag == "m" then
		local count = self:_count()
		local map = {}
		for _ = 1, count do
			local key = self:_value()
			local item = self:_value()
			if key ~= nil then
				map[key] = item
			end
		end
		return map
	elseif tag == "V" then
		local dimension = self:_next()
		if dimension == "2" then
			return Vector2.new(self:_typedNumber(), self:_typedNumber())
		end
		return Vector3.new(self:_typedNumber(), self:_typedNumber(), self:_typedNumber())
	elseif tag == "C" then
		local kind = self:_next()
		if kind == "F" then
			local components = table.create(12)
			for index = 1, 12 do
				components[index] = self:_typedNumber()
			end
			return (CFrame.new :: any)(table.unpack(components))
		elseif kind == "S" then
			local count = self:_count()
			local keypoints = table.create(count)
			for index = 1, count do
				local time = self:_typedNumber()
				local red = self:_typedNumber()
				local green = self:_typedNumber()
				local blue = self:_typedNumber()
				keypoints[index] = ColorSequenceKeypoint.new(time, Color3.new(red, green, blue))
			end
			return ColorSequence.new(keypoints)
		end
		return Color3.new(self:_typedNumber(), self:_typedNumber(), self:_typedNumber())
	elseif tag == "B" then
		if self:_next() ~= "C" then
			error("DataFig.Serializer: the payload is damaged", 0)
		end
		return BrickColor.new(self:_typedString())
	elseif tag == "U" then
		local kind = self:_next()
		if kind == "2" then
			return UDim2.new(self:_typedNumber(), self:_typedNumber(), self:_typedNumber(), self:_typedNumber())
		end
		return UDim.new(self:_typedNumber(), self:_typedNumber())
	elseif tag == "R" then
		local kind = self:_next()
		if kind == "C" then
			return Rect.new(self:_typedNumber(), self:_typedNumber(), self:_typedNumber(), self:_typedNumber())
		end
		return NumberRange.new(self:_typedNumber(), self:_typedNumber())
	elseif tag == "E" then
		if self:_next() ~= "N" then
			error("DataFig.Serializer: the payload is damaged", 0)
		end
		local enumName = self:_typedString()
		local itemName = self:_typedString()
		local enumType = (Enum :: any)[enumName]
		if enumType == nil or enumType[itemName] == nil then
			error(`DataFig.Serializer: the enum "{enumName}.{itemName}" does not exist`, 0)
		end
		return enumType[itemName]
	elseif tag == "D" then
		if self:_next() ~= "T" then
			error("DataFig.Serializer: the payload is damaged", 0)
		end
		return DateTime.fromUnixTimestampMillis(self:_typedNumber())
	elseif tag == "N" then
		local kind = self:_next()
		if kind == "R" then
			return NumberRange.new(self:_typedNumber(), self:_typedNumber())
		end
		local count = self:_count()
		local keypoints = table.create(count)
		for index = 1, count do
			local time = self:_typedNumber()
			local value = self:_typedNumber()
			local envelope = self:_typedNumber()
			keypoints[index] = NumberSequenceKeypoint.new(time, value, envelope)
		end
		return NumberSequence.new(keypoints)
	end

	error(`DataFig.Serializer: the tag "{tag}" is not known`, 0)
end

--[=[
	Turns a value into a string. Nested tables, mixed tables, arrays and the supported
	Roblox types all work.

	@param value any
	@return string
	@error "string" -- When the value has a type that cannot be saved.
]=]
function Serializer.serialize(value: any): string
	return encodeValue(value, {})
end

--[=[
	Rebuilds a value from a string made by `serialize`.

	@param payload string
	@return any
	@error "string" -- When the payload is damaged.
]=]
function Serializer.deserialize(payload: string): any
	return ReaderClass.new(payload):_value()
end

return Serializer
