--!strict

--[=[
	@class Schema
	Small schema checks for player data. Use them in `config.schema`.

	```lua
	local types = DataFig.types
	local schema = {
		Coins = types.number,
		Level = types.number,
		Inventory = types.array(types.string),
		Settings = types.record({
			Music = types.boolean,
			Volume = types.optional(types.number),
		}),
	}
	```

	The validators are `string`, `number`, `boolean`, `any`, `vector3`, `cframe`,
	`color3`, `enumItem`, `dateTime`, `udim2`, `record`, `array`, `dictionary`,
	`optional`, `union`, `literal` and `custom`.
]=]
local Schema = {}

export type DataType = { [string]: any }

--[=[
	@class DataTypes
	The validators for `config.schema`.

	```lua
	local types = DataFig.types
	local schema = {
		Coins = types.number,
		Level = types.number,
		Inventory = types.array(types.string),
		Settings = types.record({
			Music = types.boolean,
			Volume = types.optional(types.number),
		}),
	}
	```

	The validators are `string`, `number`, `boolean`, `any`, `vector3`, `cframe`,
	`color3`, `enumItem`, `dateTime`, `udim2`, `record`, `array`, `dictionary`,
	`optional`, `union`, `literal` and `custom`.
]=]
local DataTypes = {}

DataTypes.any = { kind = "any" }

DataTypes.string = { kind = "string" }

DataTypes.number = { kind = "number" }

DataTypes.boolean = { kind = "boolean" }

DataTypes.vector3 = { kind = "vector3" }

DataTypes.cframe = { kind = "cframe" }

DataTypes.color3 = { kind = "color3" }

DataTypes.enumItem = { kind = "enumitem" }

DataTypes.dateTime = { kind = "datetime" }

DataTypes.udim2 = { kind = "udim2" }

--[=[
	Accepts a table of the given fields.

	@param fields { [string]: DataType }
	@param strict boolean?
	@return DataType
]=]
function DataTypes.record(fields: { [string]: DataType }, strict: boolean?): DataType
	return { kind = "record", fields = fields, strict = strict == true }
end

--[=[
	Accepts an array where each item matches `itemType`.

	@param itemType DataType
	@return DataType
]=]
function DataTypes.array(itemType: DataType): DataType
	return { kind = "array", item = itemType }
end

--[=[
	Accepts a table with any string keys where each value matches `valueType`.

	@param valueType DataType
	@return DataType
]=]
function DataTypes.dictionary(valueType: DataType): DataType
	return { kind = "dictionary", value = valueType }
end

--[=[
	Accepts `nil` or a value that matches `innerType`.

	@param innerType DataType
	@return DataType
]=]
function DataTypes.optional(innerType: DataType): DataType
	return { kind = "optional", inner = innerType }
end

--[=[
	Accepts a value that matches one of the types.

	@param ... DataType
	@return DataType
]=]
function DataTypes.union(...: DataType): DataType
	return { kind = "union", options = { ... } }
end

--[=[
	Accepts exactly this value.

	@param expected any
	@return DataType
]=]
function DataTypes.literal(expected: any): DataType
	return { kind = "literal", expected = expected }
end

--[=[
	Accepts a value that your function agrees with.

	```lua
	local positive = types.custom("positive number", function(value)
		return typeof(value) == "number" and value > 0, "must be above zero"
	end)
	```

	@param name string
	@param check (value: any) -> (boolean, string?)
	@return DataType
]=]
function DataTypes.custom(name: string, check: (any) -> (boolean, string?)): DataType
	return { kind = "custom", name = name, check = check }
end

Schema.types = DataTypes

local TYPE_CHECKS = {
	string = "string",
	number = "number",
	boolean = "boolean",
	vector3 = "Vector3",
	cframe = "CFrame",
	color3 = "Color3",
	enumitem = "EnumItem",
	datetime = "DateTime",
	udim2 = "UDim2",
}

local function checkValue(value: any, spec: DataType, path: string, errors: { string }, limit: number)
	if #errors >= limit then
		return
	end

	local kind = spec.kind

	if kind == "any" then
		return
	end

	if kind == "optional" then
		if value ~= nil then
			checkValue(value, spec.inner, path, errors, limit)
		end
		return
	end

	if value == nil then
		table.insert(errors, `{path} is nil but must be a {kind}`)
		return
	end

	if kind == "record" then
		if type(value) ~= "table" then
			table.insert(errors, `{path} must be a table`)
			return
		end

		for fieldName, fieldType in spec.fields do
			if fieldType.kind == "optional" and value[fieldName] == nil then
				continue
			end
			checkValue(value[fieldName], fieldType, `{path}.{fieldName}`, errors, limit)
		end

		if spec.strict then
			for key in value do
				if spec.fields[key] == nil then
					table.insert(errors, `{path}.{tostring(key)} is not in the schema`)
				end
			end
		end
		return
	end

	if kind == "array" then
		if type(value) ~= "table" then
			table.insert(errors, `{path} must be an array`)
			return
		end
		for index, item in value do
			if type(index) ~= "number" then
				table.insert(errors, `{path} must be an array`)
				return
			end
			checkValue(item, spec.item, `{path}[{index}]`, errors, limit)
		end
		return
	end

	if kind == "dictionary" then
		if type(value) ~= "table" then
			table.insert(errors, `{path} must be a table`)
			return
		end
		for key, item in value do
			checkValue(item, spec.value, `{path}[{tostring(key)}]`, errors, limit)
		end
		return
	end

	if kind == "union" then
		for _, option in spec.options do
			local optionErrors: { string } = {}
			checkValue(value, option, path, optionErrors, 1)
			if #optionErrors == 0 then
				return
			end
		end
		table.insert(errors, `{path} matches none of the union types`)
		return
	end

	if kind == "literal" then
		if value ~= spec.expected then
			table.insert(errors, `{path} must be {tostring(spec.expected)}`)
		end
		return
	end

	if kind == "custom" then
		local ok, message = spec.check(value)
		if not ok then
			table.insert(errors, `{path} {message or spec.name}`)
		end
		return
	end

	local expectedType = TYPE_CHECKS[kind]
	if expectedType then
		if typeof(value) ~= expectedType then
			table.insert(errors, `{path} must be a {expectedType}, not a {typeof(value)}`)
		end
		return
	end

	table.insert(errors, `{path} uses the unknown schema kind "{tostring(kind)}"`)
end

--[=[
	Checks a value against a schema.

	@param value any
	@param spec DataType
	@param maxErrors number?
	@return (boolean, string?)
]=]
function Schema.validate(value: any, spec: DataType, maxErrors: number?): (boolean, string?)
	local errors: { string } = {}
	local limit = maxErrors or 8
	local root: DataType = spec
	if spec.kind == nil and spec.fields == nil then
		root = { kind = "record", fields = spec, strict = false }
	end
	checkValue(value, root, "data", errors, limit)

	if #errors == 0 then
		return true, nil
	end

	return false, table.concat(errors, "; ")
end

return Schema
