--!strict

--[=[
	@class Logger
	Leveled logging for DataFig. Set `config.logLevel` to `"debug"`, `"info"`,
	`"warn"`, `"error"` or `"none"`. The default is `"none"` so DataFig stays quiet.
]=]
local Logger = {} :: any
Logger.__index = Logger

export type Level = "debug" | "info" | "warn" | "error" | "none"

export type LoggerObject = {
	_name: string,
	_level: string,
	_sink: ((message: string, level: string) -> ())?,
	debug: (LoggerObject, string, ...any) -> (),
	info: (LoggerObject, string, ...any) -> (),
	warn: (LoggerObject, string, ...any) -> (),
	error: (LoggerObject, string, ...any) -> (),
	logged: (LoggerObject, string, Level, ...any) -> (),
	setLevel: (LoggerObject, Level) -> (),
	child: (LoggerObject, string) -> LoggerObject,
}

local LEVEL_VALUE = {
	debug = 10,
	info = 20,
	warn = 30,
	error = 40,
	none = 1000,
}

export type Levels = typeof(LEVEL_VALUE)

--[=[
	Creates a Logger.

	@param name string
	@param level Level?
	@param sink ((message: string, level: string) -> ())?
	@return Logger
]=]
function Logger.new(name: string, level: Level?, sink: ((message: string, level: string) -> ())?): LoggerObject
	local self = setmetatable({}, Logger)
	self._name = name
	self._level = level or "none"
	self._sink = sink
	return (self :: any) :: LoggerObject
end

--[=[
	Sets the log level.

	@param level Level
]=]
function Logger:setLevel(level: Level)
	self._level = level
end

--[=[
	Returns a logger with the same level and a longer name.

	@param name string
	@return Logger
]=]
function Logger:child(name: string): LoggerObject
	return Logger.new(`{self._name}/{name}`, self._level :: any, self._sink)
end

--[=[
	Writes a log line when the level is enabled.

	@param level Level
	@param message string
	@param ... any
]=]
function Logger:logged(level: Level, message: string, ...: any)
	local currentValue = LEVEL_VALUE[self._level] or 1000
	local messageValue = LEVEL_VALUE[level] or 1000
	if messageValue < currentValue then
		return
	end

	local formatted = message
	if select("#", ...) > 0 then
		local ok, result = pcall(string.format, message, ...)
		formatted = if ok then result else message
	end

	local line = `[DataFig] [{self._name}] {string.upper(level)}: {formatted}`
	if self._sink then
		self._sink(line, level)
	elseif level == "error" then
		warn(line)
	else
		print(line)
	end
end

function Logger:debug(message: string, ...: any)
	self:logged("debug", message, ...)
end

function Logger:info(message: string, ...: any)
	self:logged("info", message, ...)
end

function Logger:warn(message: string, ...: any)
	self:logged("warn", message, ...)
end

function Logger:error(message: string, ...: any)
	self:logged("error", message, ...)
end

return Logger
