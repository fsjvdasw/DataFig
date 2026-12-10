--!strict

--[=[
	@class Codec
	Turns a serialized payload into a short text string. DataFig uses LZW compression
	and base64 text, which keeps the payload safe for DataStore limits and easy to read
	in a dump. When compression makes a payload bigger, the payload is stored without
	compression.

	A compressed payload starts with `DF1:`. A raw payload starts with `DF0:`.
]=]
local Codec = {} :: any
Codec.__index = Codec

local LZW_PREFIX = "DF1:"
local RAW_PREFIX = "DF0:"

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local ALPHABET_INDEX: { [number]: number } = {}
for index = 1, #ALPHABET do
	ALPHABET_INDEX[string.byte(ALPHABET, index)] = index - 1
end

local function base64Encode(input: string): string
	local length = #input
	if length == 0 then
		return ""
	end

	local output = buffer.create(math.ceil(length / 3) * 4)
	local position = 0
	local index = 1

	while index <= length do
		local first = string.byte(input, index) or 0
		local second = if index + 1 <= length then string.byte(input, index + 1) or 0 else 0
		local third = if index + 2 <= length then string.byte(input, index + 2) or 0 else 0
		local chunk = first * 65536 + second * 256 + third

		buffer.writeu8(output, position, string.byte(ALPHABET, math.floor(chunk / 262144) % 64 + 1) or 0)
		buffer.writeu8(output, position + 1, string.byte(ALPHABET, math.floor(chunk / 4096) % 64 + 1) or 0)

		if index + 1 <= length then
			buffer.writeu8(output, position + 2, string.byte(ALPHABET, math.floor(chunk / 64) % 64 + 1) or 0)
		else
			buffer.writeu8(output, position + 2, 61)
		end

		if index + 2 <= length then
			buffer.writeu8(output, position + 3, string.byte(ALPHABET, chunk % 64 + 1) or 0)
		else
			buffer.writeu8(output, position + 3, 61)
		end

		position += 4
		index += 3
	end

	return buffer.tostring(output)
end

local function base64Decode(input: string): string
	local length = #input
	if length == 0 then
		return ""
	end

	local padding = 0
	if string.byte(input, length) == 61 then
		padding += 1
	end
	if length >= 2 and string.byte(input, length - 1) == 61 then
		padding += 1
	end

	local outputLength = math.floor(length / 4) * 3 - padding
	if outputLength <= 0 then
		return ""
	end

	local output = buffer.create(outputLength)
	local position = 0
	local index = 1

	while index + 3 <= length and position < outputLength do
		local first = ALPHABET_INDEX[string.byte(input, index) or 0] or 0
		local second = ALPHABET_INDEX[string.byte(input, index + 1) or 0] or 0
		local third = ALPHABET_INDEX[string.byte(input, index + 2) or 0] or 0
		local fourth = ALPHABET_INDEX[string.byte(input, index + 3) or 0] or 0
		local chunk = first * 262144 + second * 4096 + third * 64 + fourth

		if position < outputLength then
			buffer.writeu8(output, position, math.floor(chunk / 65536) % 256)
			position += 1
		end
		if position < outputLength then
			buffer.writeu8(output, position, math.floor(chunk / 256) % 256)
			position += 1
		end
		if position < outputLength then
			buffer.writeu8(output, position, chunk % 256)
			position += 1
		end

		index += 4
	end

	return buffer.tostring(output)
end

local function lzwCompress(input: string): string
	local dictionary: { [string]: number } = {}
	for value = 0, 255 do
		dictionary[string.char(value)] = value
	end

	local nextCode = 256
	local codes: { number } = {}
	local current = ""

	for index = 1, #input do
		local character = string.sub(input, index, index)
		local combined = current .. character

		if dictionary[combined] then
			current = combined
		else
			table.insert(codes, dictionary[current] or 0)
			if nextCode < 65536 then
				dictionary[combined] = nextCode
				nextCode += 1
			else
				dictionary = {}
				for value = 0, 255 do
					dictionary[string.char(value)] = value
				end
				nextCode = 256
			end
			current = character
		end
	end

	if current ~= "" then
		table.insert(codes, dictionary[current] or 0)
	end

	local output = buffer.create(#codes * 2)
	for index, code in codes do
		buffer.writeu16(output, (index - 1) * 2, code)
	end

	return buffer.tostring(output)
end

local function lzwDecompress(input: string): string
	local dictionary: { [number]: string } = {}
	for value = 0, 255 do
		dictionary[value] = string.char(value)
	end

	local nextCode = 256
	local previous: string? = nil
	local data = buffer.fromstring(input)
	local length = buffer.len(data)
	local parts: { string } = {}
	local position = 0

	while position + 1 < length do
		local code = buffer.readu16(data, position)
		position += 2

		local entry: string
		if dictionary[code] then
			entry = dictionary[code]
		elseif code == nextCode and previous ~= nil then
			entry = previous .. string.sub(previous, 1, 1)
		else
			error(`DataFig.Codec: bad compressed data at code {code}`)
		end

		table.insert(parts, entry)

		if previous ~= nil then
			if nextCode < 65536 then
				dictionary[nextCode] = previous .. string.sub(entry, 1, 1)
				nextCode += 1
			else
				dictionary = {}
				for value = 0, 255 do
					dictionary[value] = string.char(value)
				end
				nextCode = 256
			end
		end

		previous = entry
	end

	return table.concat(parts)
end

export type CodecObject = {
	_compression: string,
	encode: (CodecObject, string) -> string,
	decode: (CodecObject, string) -> string,
	isEncoded: (CodecObject, string) -> boolean,
}

--[=[
	Creates a Codec.

	@param compression "auto" | "lzw" | "none"?
	@return Codec
]=]
function Codec.new(compression: string?): CodecObject
	local self = setmetatable({}, Codec)
	self._compression = compression or "auto"
	return (self :: any) :: CodecObject
end

--[=[
	Encodes a serialized payload.

	@param payload string
	@return string
]=]
function Codec:encode(payload: string): string
	if self._compression == "none" then
		return RAW_PREFIX .. base64Encode(payload)
	end

	local compressed = base64Encode(lzwCompress(payload))
	if self._compression == "lzw" or #compressed < #payload then
		return LZW_PREFIX .. compressed
	end

	return RAW_PREFIX .. base64Encode(payload)
end

--[=[
	Decodes a payload made by `encode`. A string without a DataFig prefix is returned
	as it is, so data written before compression was enabled still loads.

	@param payload string
	@return string
]=]
function Codec:decode(payload: string): string
	if string.sub(payload, 1, 4) == LZW_PREFIX then
		return lzwDecompress(base64Decode(string.sub(payload, 5)))
	end

	if string.sub(payload, 1, 4) == RAW_PREFIX then
		return base64Decode(string.sub(payload, 5))
	end

	return payload
end

--[=[
	Returns true when the payload carries a DataFig prefix.

	@param payload string
	@return boolean
]=]
function Codec:isEncoded(payload: string): boolean
	local prefix = string.sub(payload, 1, 4)
	return prefix == LZW_PREFIX or prefix == RAW_PREFIX
end

return Codec
