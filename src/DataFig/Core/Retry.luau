--!strict

--[=[
	@class Retry
	Runs a request again when it fails. Each new try waits longer than the last one,
	with a random part (jitter) so many servers do not all try again at the same time.
]=]
local Retry = {} :: any
Retry.__index = Retry

export type Options = {
	attempts: number?,
	baseDelay: number?,
	maxDelay: number?,
	jitter: number?,
	shouldRetry: ((any) -> boolean)?,
}

export type RetryObject = {
	_attempts: number,
	_baseDelay: number,
	_maxDelay: number,
	_jitter: number,
	_shouldRetry: ((any) -> boolean)?,
	_onRetry: ((number, number, any, string?) -> ())?,
	getDelay: (RetryObject, number) -> number,
	Run: (RetryObject, () -> (boolean, any), string?) -> (boolean, any),
}

--[=[
	Creates a Retry helper.

	@param options Options
	@param onRetry ((attempt: number, delay: number, error: any, label: string?) -> ())?
	@return Retry
]=]
function Retry.new(options: Options?, onRetry: ((number, number, any, string?) -> ())?): RetryObject
	local self = setmetatable({}, Retry)
	local settings: Options = options or {}
	self._attempts = math.max(1, settings.attempts or 5)
	self._baseDelay = math.max(0, settings.baseDelay or 0.5)
	self._maxDelay = math.max(self._baseDelay, settings.maxDelay or 8)
	self._jitter = math.clamp(settings.jitter or 0.25, 0, 1)
	self._shouldRetry = settings.shouldRetry
	self._onRetry = onRetry
	return (self :: any) :: RetryObject
end

--[=[
	Returns the wait time for an attempt.

	@param attempt number
	@return number
]=]
function Retry:getDelay(attempt: number): number
	local delay = math.min(self._baseDelay * (2 ^ (attempt - 1)), self._maxDelay)
	if self._jitter > 0 then
		delay = delay * (1 - self._jitter * math.random())
	end
	return delay
end

--[=[
	Runs the callback and retries it when it fails. The callback returns `true` and a
	value on success, or `false` and an error on failure. Returns the last result.

	@param callback () -> (boolean, any)
	@param label string?
	@return (boolean, any)
]=]
function Retry:Run(callback: () -> (boolean, any), label: string?): (boolean, any)
	local attempt = 0

	while true do
		attempt += 1

		local results = table.pack(pcall(callback))
		local ok: boolean
		local result: any

		if results[1] then
			ok = results[2] == true
			result = results[3]
		else
			ok = false
			result = tostring(results[2])
		end

		if ok then
			return true, result
		end

		if attempt >= self._attempts then
			return false, `{tostring(result)} (after {attempt} tries)`
		end

		if self._shouldRetry and not self._shouldRetry(result) then
			return false, tostring(result)
		end

		local delay = self:getDelay(attempt)
		if self._onRetry then
			self._onRetry(attempt, delay, result, label)
		end

		task.wait(delay)
	end
end

return Retry
