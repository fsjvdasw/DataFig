--!strict

--[=[
	@class Table
	Deep table helpers used by DataFig. Not part of the public API.
]=]
local Table = {}

--[=[
	Copies a table and every nested table.

	@param source any
	@return any
]=]
function Table.deepClone(source: any): any
	if type(source) ~= "table" then
		return source
	end

	local clone = {}
	for key, value in source :: any do
		clone[Table.deepClone(key)] = Table.deepClone(value)
	end

	return clone
end

--[=[
	Adds missing keys from `template` into `target` without change to existing values.
	Returns the amount of added keys.

	@param target table
	@param template table
	@return number
]=]
function Table.reconcile(target: any, template: any): number
	if type(target) ~= "table" or type(template) ~= "table" then
		return 0
	end

	local added = 0
	for key, templateValue in template do
		local currentValue = target[key]
		if currentValue == nil then
			target[key] = Table.deepClone(templateValue)
			added += 1
		elseif type(currentValue) == "table" and type(templateValue) == "table" then
			added += Table.reconcile(currentValue, templateValue)
		end
	end

	return added
end

--[=[
	Compares two values and every nested table.

	@param left any
	@param right any
	@return boolean
]=]
function Table.deepEqual(left: any, right: any): boolean
	if type(left) ~= type(right) then
		return false
	end

	if type(left) ~= "table" then
		return left == right
	end

	for key, value in left do
		if not Table.deepEqual(value, right[key]) then
			return false
		end
	end

	for key in right do
		if left[key] == nil then
			return false
		end
	end

	return true
end

--[=[
	Returns a shallow copy of the keys of a table.

	@param source table
	@return { any }
]=]
function Table.keys(source: any): { any }
	local keys = {}
	for key in source do
		table.insert(keys, key)
	end
	return keys
end

--[=[
	Returns a compact string of a table, for logs only.

	@param source table
	@return string
]=]
function Table.describe(source: any): string
	if type(source) ~= "table" then
		return tostring(source)
	end

	local parts = {}
	local index = 0
	for key, value in source do
		index += 1
		if index > 12 then
			table.insert(parts, "...")
			break
		end
		table.insert(parts, `{tostring(key)}={tostring(value)}`)
	end

	return "{" .. table.concat(parts, ", ") .. "}"
end

return Table
