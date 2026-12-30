--!strict
-- OpenTelemetry for Luau: traces, logs and metrics, sent as OTLP/HTTP JSON.
--
-- In Roblox, call `Otel.start({ serviceName = "my-game" })` once in a server script.
-- Everywhere else (Lune, tests), `Otel.new(host)` takes a clock, a JSON encoder and a
-- transport, so the same file runs without Roblox.
--
-- Names follow the OpenTelemetry specification. `end` is a reserved word in Luau, so a
-- span ends with `span:finish()`. Times are Unix seconds and may have a fraction.
-- After start-up nothing in here throws: bad input is ignored, with one warning.

local VERSION = "0.1.0"

export type AttributeValue = string | number | boolean | { any } | { [string]: any }
export type Attributes = { [string]: AttributeValue }
export type Signal = "traces" | "logs" | "metrics"
export type SpanKind = "internal" | "server" | "client" | "producer" | "consumer"
export type StatusCode = "unset" | "ok" | "error"

export type SpanContext = {
	traceId: string, -- 32 hex digits
	spanId: string, -- 16 hex digits
	traceFlags: number, -- 1 when sampled
	isRemote: boolean?,
}
export type Span = {
	spanContext: (self: Span) -> SpanContext,
	isRecording: (self: Span) -> boolean,
	setAttribute: (self: Span, key: string, value: AttributeValue) -> Span,
	setAttributes: (self: Span, attributes: Attributes) -> Span,
	addEvent: (self: Span, name: string, attributes: Attributes?, time: number?) -> Span,
	addLink: (self: Span, target: Span | SpanContext, attributes: Attributes?) -> Span,
	setStatus: (self: Span, code: StatusCode, description: string?) -> Span,
	updateName: (self: Span, name: string) -> Span,
	recordException: (self: Span, problem: any, attributes: Attributes?) -> Span,
	finish: (self: Span, endTime: number?) -> (),
}
export type Link = { context: Span | SpanContext, attributes: Attributes? }
export type SpanOptions = {
	kind: SpanKind?,
	attributes: Attributes?,
	links: { Link }?,
	startTime: number?,
	parent: (Span | SpanContext)?, -- the active span when left out
	root: boolean?, -- true starts a new trace, whatever is active
}
export type Tracer = {
	startSpan: (self: Tracer, name: string, options: SpanOptions?) -> Span,
	-- withSpan(name, fn) or withSpan(name, options, fn)
	withSpan: (self: Tracer, name: string, options: any, fn: ((span: Span) -> ...any)?) -> ...any,
}

export type LogRecord = {
	eventName: string?,
	body: any?,
	severityNumber: number?,
	severityText: string?,
	attributes: Attributes?,
	timestamp: number?,
	observedTimestamp: number?,
	context: (Span | SpanContext)?, -- the active span when left out
}
export type Logger = { emit: (self: Logger, record: LogRecord) -> () }

export type InstrumentOptions = {
	unit: string?,
	description: string?,
	advice: { explicitBucketBoundaries: { number }? }?, -- for histograms, smallest first
}
export type Counter = { add: (self: Counter, value: number, attributes: Attributes?) -> () }
export type Recorder = { record: (self: Recorder, value: number, attributes: Attributes?) -> () }
export type Observe = (value: number, attributes: Attributes?) -> ()
export type Observable = { addCallback: (self: Observable, callback: (observe: Observe) -> ()) -> () }
type CreateObservable = (self: Meter, name: string, options: InstrumentOptions?, callback: ((observe: Observe) -> ())?) -> Observable
export type Meter = {
	createCounter: (self: Meter, name: string, options: InstrumentOptions?) -> Counter,
	createUpDownCounter: (self: Meter, name: string, options: InstrumentOptions?) -> Counter,
	createHistogram: (self: Meter, name: string, options: InstrumentOptions?) -> Recorder,
	createGauge: (self: Meter, name: string, options: InstrumentOptions?) -> Recorder,
	createObservableCounter: CreateObservable,
	createObservableUpDownCounter: CreateObservable,
	createObservableGauge: CreateObservable,
}

export type ScopeOptions = { schemaUrl: string?, attributes: Attributes? }
export type Provider = {
	getTracer: (self: Provider, name: string, version: string?, options: ScopeOptions?) -> Tracer,
	getMeter: (self: Provider, name: string, version: string?, options: ScopeOptions?) -> Meter,
	getLogger: (self: Provider, name: string, version: string?, options: ScopeOptions?) -> Logger,
	isEnabled: (self: Provider) -> boolean,
	getDroppedCount: (self: Provider) -> number, -- records that were lost
	forceFlush: (self: Provider, timeout: number?) -> boolean,
	shutdown: (self: Provider, timeout: number?) -> boolean,
}

-- What the library needs from the place it runs in.
export type Host = {
	resource: Attributes,
	now: () -> number,
	encode: (value: any) -> string,
	-- Returns the HTTP status (0 when no answer came), the headers and the body.
	send: (body: string, signal: Signal) -> (number, { [string]: string }?, string?),
	decode: ((text: string) -> any)?,
	wait: ((seconds: number) -> ())?,
	warn: ((message: string) -> ())?,
	sampleRatio: number?, -- share of new traces to keep, 0 to 1
	maxQueue: number?,
	maxBatch: number?,
}

export type SecretRef = { secret: string, prefix: string? }
export type StartOptions = {
	serviceName: string,
	serviceVersion: string?,
	-- Base URL of the OTLP/HTTP receiver; /v1/traces and so on are added.
	endpoint: (string | SecretRef)?,
	headers: { [string]: string | SecretRef }?,
	-- Studio sends here instead, without the headers above. False: same as live.
	studioEndpoint: (string | false)?,
	resource: Attributes?,
	sampleRatio: number?,
	exportInterval: number?, -- seconds between sending spans and logs, default 5
	metricInterval: number?, -- seconds between sending metrics, default 60
	compression: ("gzip" | "none")?, -- default gzip
	shutdownOnClose: boolean?, -- default true; false when you call shutdown() yourself
	disabled: boolean?,
}

local MAX_ATTRIBUTES = 128
local MAX_EVENTS = 128
local MAX_LINKS = 128
local MAX_SERIES = 2000 -- per instrument
local MAX_ATTEMPTS = 10
local FIRST_BACKOFF, LONGEST_BACKOFF = 5, 60
local DEFAULT_BOUNDS = { 0, 5, 10, 25, 50, 75, 100, 250, 500, 750, 1000, 2500, 5000, 7500, 10000 }
local CUMULATIVE = 2
local RETRYABLE = { [0] = true, [408] = true, [429] = true, [502] = true, [503] = true, [504] = true }
local KINDS = { internal = 1, server = 2, client = 3, producer = 4, consumer = 5 }
local STATUS = { unset = 0, ok = 1, error = 2 }
local FIELDS = {
	traces = { "resourceSpans", "scopeSpans", "spans", "rejectedSpans" },
	logs = { "resourceLogs", "scopeLogs", "logRecords", "rejectedLogRecords" },
	metrics = { "resourceMetrics", "scopeMetrics", "metrics", "rejectedDataPoints" },
}

-- Ids -----------------------------------------------------------------------------

-- Its own generator, so that ids never disturb a game that seeds math.random.
local RandomClass: any = (Random :: any)
local generator = if RandomClass then RandomClass.new() else nil

local function randomHex(bytes: number): string
	local out = table.create(bytes)
	repeat
		local any = false
		for i = 1, bytes do
			local byte = if generator then generator:NextInteger(0, 255) else math.random(0, 255)
			any = any or byte ~= 0
			out[i] = string.format("%02x", byte)
		end
	until any -- all zeros is not a valid id
	return table.concat(out)
end

-- Values --------------------------------------------------------------------------

-- Nanoseconds since 1970 do not fit in a double, so the string is built in parts.
local function nanos(time: number): string
	local seconds = math.floor(time)
	local micros = math.floor((time - seconds) * 1e6 + 0.5)
	if micros >= 1e6 then
		seconds, micros = seconds + 1, 0
	end
	return string.format("%d%06d000", seconds, micros)
end

-- One invalid byte would make the whole batch impossible to encode.
local function text(value: any): string
	local s = tostring(value)
	return if utf8.len(s) then s else (s:gsub("[\128-\255]", "?"))
end

local function isTime(value: any): boolean
	return type(value) == "number" and value >= 0 and value < 1e11
end

-- An OTLP AnyValue, or nil when the value cannot be sent.
local function encodeValue(value: any, depth: number?): any
	local kind, level = type(value), depth or 0
	if kind == "string" then
		return { stringValue = text(value) }
	elseif kind == "boolean" then
		return { boolValue = value }
	elseif kind == "number" then
		if value ~= value then
			return { doubleValue = "NaN" }
		elseif math.abs(value) == math.huge then
			return { doubleValue = if value > 0 then "Infinity" else "-Infinity" }
		elseif value % 1 == 0 and math.abs(value) < 2 ^ 53 then
			return { intValue = string.format("%d", value) }
		end
		return { doubleValue = value }
	elseif kind == "table" and level < 8 then
		local list = {}
		if #value > 0 or next(value) == nil then
			for _, item in ipairs(value) do
				table.insert(list, encodeValue(item, level + 1) or { stringValue = "" })
			end
			return { arrayValue = { values = list } }
		end
		for key, item in pairs(value) do
			local encoded = encodeValue(item, level + 1)
			if type(key) == "string" and encoded then
				table.insert(list, { key = text(key), value = encoded })
			end
		end
		return { kvlistValue = { values = list } }
	end
	return nil
end

-- Attributes in the form they are sent in, copied so that later changes to the
-- caller's table do no harm.
local AttributeSet = {}
AttributeSet.__index = AttributeSet

local function newAttributes(warnOnce: (string) -> (), attributes: any): any
	local set = setmetatable({ values = {}, count = 0, dropped = 0, warnOnce = warnOnce }, AttributeSet)
	set:merge(attributes)
	return set
end

function AttributeSet.set(self: any, key: any, value: any)
	if value == nil then
		return
	end
	local encoded = if type(key) == "string" and key ~= "" then encodeValue(value) else nil
	if not encoded then
		self.warnOnce(`attribute "{text(key)}" is ignored: a {typeof(value)} cannot be sent, or the key is not a name`)
		return
	end
	key = text(key)
	if self.values[key] == nil then
		if self.count >= MAX_ATTRIBUTES then
			self.dropped += 1
			return
		end
		self.count += 1
	end
	self.values[key] = encoded
end

function AttributeSet.merge(self: any, attributes: any)
	if type(attributes) == "table" then
		for key, value in pairs(attributes) do
			self:set(key, value)
		end
	elseif attributes ~= nil then
		self.warnOnce(`attributes must be a table, not a {typeof(attributes)}`)
	end
end

function AttributeSet.list(self: any): { any }?
	local out = {}
	for key, value in self.values do
		table.insert(out, { key = key, value = value })
	end
	-- An empty Lua table is ambiguous in JSON, so the field is left out instead.
	return if #out > 0 then out else nil
end

local function orNil(count: number): number?
	return if count > 0 then count else nil
end

-- Context -------------------------------------------------------------------------

-- The span that `withSpan` made active, for each coroutine.
local active: { [thread]: any } = setmetatable({}, { __mode = "k" }) :: any

-- Takes a span or a span context, returns a valid span context or nil.
local function contextOf(from: any): any
	if type(from) ~= "table" then
		return nil
	end
	local context = rawget(from, "_context") or from
	local traceId, spanId = rawget(context, "traceId"), rawget(context, "spanId")
	if type(traceId) ~= "string" or type(spanId) ~= "string" or #traceId ~= 32 or #spanId ~= 16 then
		return nil
	end
	return context
end

-- Spans ---------------------------------------------------------------------------

local SpanClass = {}
SpanClass.__index = SpanClass

function SpanClass.spanContext(self: any): any
	return self._context
end

function SpanClass.isRecording(self: any): boolean
	return self._recording
end

function SpanClass.setAttribute(self: any, key: string, value: any): any
	if self._recording then
		self._attributes:set(key, value)
	end
	return self
end

function SpanClass.setAttributes(self: any, attributes: any): any
	if self._recording then
		self._attributes:merge(attributes)
	end
	return self
end

function SpanClass.addEvent(self: any, name: string, attributes: any, time: number?): any
	if not self._recording then
		return self
	end
	if #self._events >= MAX_EVENTS then
		self._droppedEvents += 1
		return self
	end
	local provider = self._tracer._provider
	local set = newAttributes(provider._warnOnce, attributes)
	table.insert(self._events, {
		name = text(name),
		timeUnixNano = nanos(if isTime(time) then time :: number else provider._host.now()),
		attributes = set:list(),
		droppedAttributesCount = orNil(set.dropped),
	})
	return self
end

-- Points at a span, in this trace or another, that has to do with this one.
function SpanClass.addLink(self: any, target: any, attributes: any): any
	local context = contextOf(target)
	if not self._recording or not context then
		return self
	end
	if #self._links >= MAX_LINKS then
		self._droppedLinks += 1
		return self
	end
	local set = newAttributes(self._tracer._provider._warnOnce, attributes)
	table.insert(self._links, {
		traceId = context.traceId,
		spanId = context.spanId,
		attributes = set:list(),
		droppedAttributesCount = orNil(set.dropped),
		flags = (context.traceFlags or 0) + 256 + (if context.isRemote then 512 else 0),
	})
	return self
end

-- "ok" is final, and "unset" changes nothing. Only an error has a description.
function SpanClass.setStatus(self: any, code: StatusCode, description: string?): any
	local number = STATUS[code]
	if not number then
		self._tracer._provider._warnOnce(`status "{text(code)}" is ignored: use "ok" or "error"`)
	elseif self._recording and number > 0 and self._status.code ~= 1 then
		self._status = { code = number, message = if number == 2 and description ~= nil then text(description) else nil }
	end
	return self
end

function SpanClass.updateName(self: any, name: string): any
	if self._recording then
		self._name = text(name)
	end
	return self
end

-- Adds an event for something that went wrong. It does not change the status: call
-- setStatus("error") too when the whole operation failed.
function SpanClass.recordException(self: any, problem: any, attributes: any): any
	if self._recording then
		local all: any = { ["exception.message"] = text(problem) }
		if type(attributes) == "table" then
			for key, value in pairs(attributes) do
				all[key] = value
			end
		end
		self:addEvent("exception", all)
	end
	return self
end

-- `endTime` is when it really ended, if that was earlier. After this nothing changes.
function SpanClass.finish(self: any, endTime: number?)
	if not self._recording then
		return
	end
	self._recording = false
	local tracer, context = self._tracer, self._context
	local provider = tracer._provider
	provider:_enqueue("traces", tracer._scope, {
		traceId = context.traceId,
		spanId = context.spanId,
		parentSpanId = self._parentSpanId,
		flags = context.traceFlags + 256 + (if self._remoteParent then 512 else 0),
		name = self._name,
		kind = self._kind,
		startTimeUnixNano = nanos(self._startTime),
		endTimeUnixNano = nanos(math.max(self._startTime, if isTime(endTime) then endTime :: number else provider._host.now())),
		attributes = self._attributes:list(),
		droppedAttributesCount = orNil(self._attributes.dropped),
		events = if #self._events > 0 then self._events else nil,
		droppedEventsCount = orNil(self._droppedEvents),
		links = if #self._links > 0 then self._links else nil,
		droppedLinksCount = orNil(self._droppedLinks),
		status = if self._status.code > 0 then self._status else nil,
	})
end

local TracerClass = {}
TracerClass.__index = TracerClass

function TracerClass.startSpan(self: any, name: string, options: any): any
	local provider = self._provider
	local given: any = if type(options) == "table" then options else {}
	local parent: any = nil
	if not given.root then
		parent = contextOf(given.parent) or contextOf(active[coroutine.running()])
	end
	if not provider:isEnabled() then
		-- Does nothing, but passes on the context it was given.
		local context = parent or { traceId = string.rep("0", 32), spanId = string.rep("0", 16), traceFlags = 0 }
		return setmetatable({ _tracer = self, _context = context, _recording = false }, SpanClass)
	end
	local traceId = if parent then parent.traceId else randomHex(16)
	local sampled: boolean
	if parent then
		sampled = (parent.traceFlags or 0) % 2 == 1
	else
		sampled = tonumber(traceId:sub(20), 16) :: number / 16 ^ 13 >= 1 - provider._sampleRatio
	end
	local span: any = setmetatable({
		_tracer = self,
		_context = table.freeze({ traceId = traceId, spanId = randomHex(8), traceFlags = if sampled then 1 else 0, isRemote = false }),
		_recording = sampled,
	}, SpanClass)
	if not sampled then
		return span
	end
	span._name = text(name)
	span._kind = KINDS[given.kind or "internal"] or KINDS.internal
	span._parentSpanId = if parent then parent.spanId else nil
	span._remoteParent = parent ~= nil and parent.isRemote == true
	span._startTime = if isTime(given.startTime) then given.startTime else provider._host.now()
	span._attributes = newAttributes(provider._warnOnce, given.attributes)
	span._events, span._droppedEvents = {}, 0
	span._links, span._droppedLinks = {}, 0
	span._status = { code = 0 }
	if type(given.links) == "table" then
		for _, link in ipairs(given.links) do
			local item: any = if type(link) == "table" then link else {}
			span:addLink(item.context, item.attributes)
		end
	end
	return span
end

-- Runs `fn(span)` with the span active: spans and logs made inside, in the same
-- coroutine, belong to it. The span ends with the function. An error is recorded on
-- the span and then thrown on.
function TracerClass.withSpan(self: any, name: string, options: any, fn: any): ...any
	if type(options) == "function" then
		options, fn = nil, options
	end
	local span = self:startSpan(name, options)
	local thread = coroutine.running()
	local before = active[thread]
	active[thread] = span
	local stack = ""
	local result = table.pack(xpcall(fn, function(problem)
		stack = debug.traceback()
		return problem
	end, span))
	active[thread] = before
	if not result[1] then
		local problem = result[2]
		span:recordException(problem, { ["exception.stacktrace"] = stack })
		span:setStatus("error", text(problem))
		span:finish()
		error(problem, 0)
	end
	span:finish()
	return table.unpack(result, 2, result.n)
end

-- Logs ----------------------------------------------------------------------------

local LoggerClass = {}
LoggerClass.__index = LoggerClass

-- With an `eventName` the record is an event: something that happened at one moment.
function LoggerClass.emit(self: any, record: any)
	local provider = self._provider
	if not provider:isEnabled() or type(record) ~= "table" then
		return
	end
	local context = contextOf(record.context) or contextOf(active[coroutine.running()])
	local set = newAttributes(provider._warnOnce, record.attributes)
	local now = provider._host.now()
	provider:_enqueue("logs", self._scope, {
		timeUnixNano = nanos(if isTime(record.timestamp) then record.timestamp else now),
		observedTimeUnixNano = nanos(if isTime(record.observedTimestamp) then record.observedTimestamp else now),
		severityNumber = if type(record.severityNumber) == "number" then record.severityNumber else nil,
		severityText = if record.severityText ~= nil then text(record.severityText) else nil,
		eventName = if record.eventName ~= nil then text(record.eventName) else nil,
		body = encodeValue(record.body),
		attributes = set:list(),
		droppedAttributesCount = orNil(set.dropped),
		traceId = if context then context.traceId else nil,
		spanId = if context then context.spanId else nil,
		flags = if context then context.traceFlags or 0 else nil,
	})
end

-- Metrics -------------------------------------------------------------------------

-- The same attributes give the same text, in whatever order they come.
local function identity(value: any, depth: number?): string
	local level = depth or 0
	if type(value) ~= "table" then
		return `{type(value)}:{#tostring(value)}:{tostring(value)}`
	elseif level >= 8 then
		return "..."
	end
	local parts = {}
	for key, item in pairs(value) do
		table.insert(parts, `{identity(key, level + 1)}={identity(item, level + 1)}`)
	end
	table.sort(parts)
	return `\{{table.concat(parts, ",")}}`
end

local Instrument = {}
Instrument.__index = Instrument

-- The time series for these attributes, or nil when nothing is being recorded.
function Instrument._point(self: any, value: any, attributes: any): any
	local provider = self._provider
	if self._invalid or not provider:isEnabled() then
		return nil
	end
	if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then
		provider._warnOnce(`{self._name}: only a finite number can be recorded`)
		return nil
	end
	local id = if type(attributes) == "table" and next(attributes) ~= nil then identity(attributes) else ""
	local point = self._points[id]
	if not point then
		if self._series >= MAX_SERIES - 1 then
			-- Too many combinations: the rest is counted together.
			id, attributes = "overflow", { ["otel.metric.overflow"] = true }
			point = self._points[id]
			provider._warnOnce(`{self._name}: more than {MAX_SERIES} combinations of attributes, the rest is counted together`)
		end
		if not point then
			point = { value = 0, attributes = newAttributes(provider._warnOnce, attributes):list() }
			if self._bounds then
				point.count, point.sum = 0, 0
				point.buckets = table.create(#self._bounds + 1, 0)
			end
			self._points[id] = point
			self._series += 1
		end
	end
	return point
end

function Instrument.add(self: any, value: number, attributes: any)
	if self._monotonic and type(value) == "number" and value < 0 then
		self._provider._warnOnce(`{self._name}: a counter cannot go down`)
		return
	end
	local point = self:_point(value, attributes)
	if point then
		point.value += value
	end
end

function Instrument.record(self: any, value: number, attributes: any)
	local point = self:_point(value, attributes)
	if not point then
		return
	end
	if not self._bounds then
		point.value = value
		return
	end
	local bucket = #self._bounds + 1
	for i, limit in self._bounds do
		if value <= limit then
			bucket = i
			break
		end
	end
	point.buckets[bucket] += 1
	point.count += 1
	point.sum += value
	point.min = math.min(point.min or value, value)
	point.max = math.max(point.max or value, value)
end

-- `callback(observe)` runs before every export and calls `observe(value, attributes)`.
function Instrument.addCallback(self: any, callback: any)
	if type(callback) == "function" then
		table.insert(self._callbacks, callback)
	end
end

function Instrument._collect(self: any, now: string, began: string): any
	if self._callbacks then
		self._points, self._series = {}, 0 -- only what is observed now
		for _, callback in self._callbacks do
			local ok, problem = pcall(callback, function(value, attributes)
				local point = self:_point(value, attributes)
				if point then
					point.value = value
				end
			end)
			if not ok then
				self._provider._warnOnce(`{self._name}: the callback failed: {text(problem)}`)
			end
		end
	end
	local points = {}
	for _, point in self._points do
		local item: any = { attributes = point.attributes, timeUnixNano = now }
		if self._type ~= "gauge" then
			item.startTimeUnixNano = began
		end
		if self._bounds then
			item.count, item.sum = string.format("%d", point.count), point.sum
			item.min, item.max = point.min, point.max
			item.explicitBounds, item.bucketCounts = self._bounds, {}
			for i, n in point.buckets do
				item.bucketCounts[i] = string.format("%d", n)
			end
		else
			item.asDouble = point.value
		end
		table.insert(points, item)
	end
	if #points == 0 then
		return nil
	end
	local data: any = { dataPoints = points }
	if self._type ~= "gauge" then
		data.aggregationTemporality = CUMULATIVE
	end
	if self._type == "sum" then
		data.isMonotonic = self._monotonic
	end
	return { name = self._name, unit = self._unit, description = self._description, [self._type] = data }
end

local MeterClass = {}
MeterClass.__index = MeterClass

local function create(meter: any, kind: string, dataType: string, name: any, options: any): any
	local provider = meter._provider
	local given: any = if type(options) == "table" then options else {}
	local id = string.lower(text(name))
	local known = meter._instruments[id]
	if known then
		if known._kind ~= kind or known._unit ~= given.unit then
			provider._warnOnce(`metric "{text(name)}" is created twice, with a different kind or unit; the first one counts`)
		end
		if known._kind == kind then
			return known
		end
	end
	local instrument: any = setmetatable({
		_provider = provider,
		_name = text(name),
		_kind = kind,
		_type = dataType,
		_unit = given.unit,
		_description = given.description,
		_monotonic = kind == "counter" or kind == "observableCounter",
		_points = {},
		_series = 0,
	}, Instrument)
	if dataType == "histogram" then
		local advice = given.advice
		local bounds = if type(advice) == "table" then advice.explicitBucketBoundaries else nil
		instrument._bounds = table.clone(if type(bounds) == "table" and #bounds > 0 then bounds else DEFAULT_BOUNDS)
		table.sort(instrument._bounds)
	end
	if type(name) ~= "string" or #name > 255 or not string.match(name, "^%a[%w_%.%-/]*$") then
		provider._warnOnce(`metric "{text(name)}" is ignored: a name starts with a letter and has only letters, digits and _ . - /`)
		instrument._invalid = true
	elseif known then
		instrument._invalid = true
	else
		meter._instruments[id] = instrument
		table.insert(meter._order, instrument)
	end
	return instrument
end

local function createObservable(kind: string, dataType: string)
	return function(self: any, name: string, options: any, callback: any): any
		local instrument = create(self, kind, dataType, name, options)
		instrument._callbacks = instrument._callbacks or {}
		instrument:addCallback(callback)
		return instrument
	end
end

function MeterClass.createCounter(self: any, name: string, options: any): any
	return create(self, "counter", "sum", name, options)
end
function MeterClass.createUpDownCounter(self: any, name: string, options: any): any
	return create(self, "upDownCounter", "sum", name, options)
end
function MeterClass.createHistogram(self: any, name: string, options: any): any
	return create(self, "histogram", "histogram", name, options)
end
function MeterClass.createGauge(self: any, name: string, options: any): any
	return create(self, "gauge", "gauge", name, options)
end
MeterClass.createObservableCounter = createObservable("observableCounter", "sum")
MeterClass.createObservableUpDownCounter = createObservable("observableUpDownCounter", "sum")
MeterClass.createObservableGauge = createObservable("observableGauge", "gauge")

-- Provider ------------------------------------------------------------------------

local ProviderClass = {}
ProviderClass.__index = ProviderClass

local function newProvider(): any
	local warned: { [string]: boolean } = {}
	local self: any
	self = setmetatable({
		_host = nil,
		_closed = false,
		_scoped = {}, -- tracers, meters and loggers by scope
		_meters = {},
		_queues = { traces = {}, logs = {} },
		_exports = {
			traces = { busy = false, attempts = 0, retryAt = 0 },
			logs = { busy = false, attempts = 0, retryAt = 0 },
			metrics = { busy = false, attempts = 0, retryAt = 0 },
		},
		_dropped = 0,
		_sampleRatio = 1,
		_maxQueue = 2048,
		_maxBatch = 256,
		_warn = function(message: string)
			local host = self._host
			if host and host.warn then
				pcall(host.warn, `[otel] {message}`)
			end
		end,
		_warnOnce = function(message: string)
			if not warned[message] then
				warned[message] = true
				self._warn(message)
			end
		end,
	}, ProviderClass)
	return self
end

function ProviderClass._configure(self: any, host: Host)
	self._host = host
	self._sampleRatio = math.clamp(host.sampleRatio or 1, 0, 1)
	self._maxQueue = math.max(1, host.maxQueue or 2048)
	self._maxBatch = math.max(1, host.maxBatch or 256)
	self._startTime = host.now()
	self._resource = { attributes = newAttributes(self._warnOnce, host.resource):list() }
end

function ProviderClass.isEnabled(self: any): boolean
	return self._host ~= nil and not self._closed
end

function ProviderClass.getDroppedCount(self: any): number
	return self._dropped
end

function ProviderClass._get(self: any, class: any, kind: string, name: any, version: any, options: any): any
	local given: any = if type(options) == "table" then options else {}
	local id = `{kind}|{text(name or "")}|{text(version or "")}|{text(given.schemaUrl or "")}`
	local found = self._scoped[id]
	if not found then
		found = setmetatable({
			_provider = self,
			_scope = {
				schemaUrl = given.schemaUrl,
				scope = {
					name = text(name or ""),
					version = if version ~= nil then text(version) else nil,
					attributes = newAttributes(self._warnOnce, given.attributes):list(),
				},
			},
		}, class)
		if kind == "meter" then
			found._instruments, found._order = {}, {}
			table.insert(self._meters, found)
		end
		self._scoped[id] = found
	end
	return found
end

function ProviderClass.getTracer(self: any, name: string, version: string?, options: any): any
	return self:_get(TracerClass, "tracer", name, version, options)
end
function ProviderClass.getMeter(self: any, name: string, version: string?, options: any): any
	return self:_get(MeterClass, "meter", name, version, options)
end
function ProviderClass.getLogger(self: any, name: string, version: string?, options: any): any
	return self:_get(LoggerClass, "logger", name, version, options)
end

function ProviderClass._enqueue(self: any, signal: "traces" | "logs", scope: any, data: any)
	if not self:isEnabled() then
		return
	end
	local queue = self._queues[signal]
	if #queue >= self._maxQueue then
		self._dropped += 1
		self._warnOnce("the queue is full, so new records are lost until it is sent")
		return
	end
	table.insert(queue, { scope = scope, data = data })
end

-- Sends one request. Returns "sent", "retry" or "failed".
function ProviderClass._post(self: any, signal: Signal, records: { any }): "sent" | "retry" | "failed"
	local host, state, fields = self._host, self._exports[signal], FIELDS[signal]
	local scopes, byScope = {}, {}
	for _, record in records do
		local group = byScope[record.scope]
		if not group then
			group = { scope = record.scope.scope, schemaUrl = record.scope.schemaUrl, [fields[3]] = {} }
			byScope[record.scope] = group
			table.insert(scopes, group)
		end
		table.insert(group[fields[3]], record.data)
	end
	local encoded, body = pcall(host.encode, { [fields[1]] = { { resource = self._resource, [fields[2]] = scopes } } })
	if not encoded then
		self._warn(`{signal} could not be encoded: {text(body)}`)
		return "failed"
	end
	local ran, status: any, headers: any, reply: any = pcall(host.send :: any, body, signal)
	if not ran then
		status, headers, reply = 0, nil, text(status)
	end
	if status >= 200 and status < 300 then
		if state.attempts > 0 then
			self._warn(`{signal} are being sent again`)
		end
		state.attempts, state.retryAt = 0, 0
		self:_partial(signal, reply)
		return "sent"
	end
	local why = if status == 0 then "no answer" else `status {status}`
	if type(reply) == "string" and reply ~= "" then
		why ..= `: {text(string.sub(reply, 1, 200))}`
	end
	if not RETRYABLE[status :: number] then
		self._warnOnce(`{signal} were refused ({why})`)
		return "failed"
	end
	state.attempts += 1
	-- Twice as long each time, and a bit random so that servers do not all retry at once.
	local delay = math.min(LONGEST_BACKOFF, FIRST_BACKOFF * 2 ^ (state.attempts - 1)) * (0.8 + 0.4 * math.random())
	for key, value in pairs(headers or {}) do
		if string.lower(key :: any) == "retry-after" and tonumber(value) then
			delay = math.clamp(tonumber(value) :: number, 0, 3600)
		end
	end
	state.retryAt = host.now() + delay
	if state.attempts == 1 then
		self._warn(`{signal} could not be sent ({why}), trying again later`)
	end
	return "retry"
end

-- The receiver took the request but not every record. Those must not be sent again.
function ProviderClass._partial(self: any, signal: Signal, reply: any)
	local decode = self._host.decode
	if not decode or type(reply) ~= "string" or not string.find(reply, "partialSuccess", 1, true) then
		return
	end
	local ok, answer = pcall(decode, reply)
	local partial = if ok and type(answer) == "table" then answer.partialSuccess else nil
	if type(partial) == "table" then
		local rejected = tonumber(partial[FIELDS[signal][4]]) or 0
		self._dropped += rejected
		if rejected > 0 or partial.errorMessage then
			self._warnOnce(`{signal}: {rejected} refused: {text(partial.errorMessage or "")}`)
		end
	end
end

-- Sends what is queued, unless it has to wait after a failure.
function ProviderClass._flushQueue(self: any, signal: "traces" | "logs", force: boolean?): boolean
	local state = self._exports[signal]
	if not self._host or state.busy then
		return false
	end
	if not force and self._host.now() < state.retryAt then
		return false
	end
	state.busy = true
	local fine = true
	while #self._queues[signal] > 0 do
		-- The batch leaves the queue before the request, which may take a while.
		local queue = self._queues[signal]
		local count = math.min(#queue, self._maxBatch)
		local batch = table.move(queue, 1, count, 1, {})
		self._queues[signal] = table.move(queue, count + 1, #queue, 1, {})
		local outcome = self:_post(signal, batch)
		if outcome == "retry" and (force or state.attempts < MAX_ATTEMPTS) then
			-- Back in front. What no longer fits is lost.
			local newer = self._queues[signal]
			local room = math.min(#newer, math.max(0, self._maxQueue - count))
			self._dropped += #newer - room
			self._queues[signal] = table.move(newer, 1, room, count + 1, batch)
			fine = false
			break
		elseif outcome ~= "sent" then
			self._dropped += count
			fine = false
			if outcome == "retry" then
				state.attempts = 0
				self._warn(`gave up on {count} {signal} after {MAX_ATTEMPTS} attempts`)
				break
			end
		end
	end
	state.busy = false
	return fine
end

-- Sends the current value of every metric. The numbers are totals since the start, so
-- a lost request needs no retry: the next one has everything.
function ProviderClass._flushMetrics(self: any, force: boolean?): boolean
	local state = self._exports.metrics
	if not self._host or state.busy then
		return false
	end
	if not force and self._host.now() < state.retryAt then
		return false
	end
	state.busy = true
	local now, began = nanos(self._host.now()), nanos(self._startTime)
	local records = {}
	for _, meter in self._meters do
		for _, instrument in meter._order do
			local data = instrument:_collect(now, began)
			if data then
				table.insert(records, { scope = meter._scope, data = data })
			end
		end
	end
	local fine = #records == 0 or self:_post("metrics", records) == "sent"
	state.busy = false
	return fine
end

-- Sends everything now. Returns true when all of it arrived. It yields.
function ProviderClass.forceFlush(self: any, timeout: number?): boolean
	local host = self._host
	if not host then
		return true
	end
	local deadline = host.now() + (timeout or 10)
	local fine = true
	for _, signal in { "traces", "logs", "metrics" } do
		if host.now() >= deadline then
			return false
		end
		while self._exports[signal].busy and host.wait and host.now() < deadline do
			(host :: any).wait(0.05)
		end
		local sent = if signal == "metrics" then self:_flushMetrics(true) else self:_flushQueue(signal, true)
		fine = sent and fine
	end
	return fine
end

-- Sends everything and then stops for good. It tries again until the timeout.
function ProviderClass.shutdown(self: any, timeout: number?): boolean
	if not self:isEnabled() then
		return false
	end
	local host = self._host
	local deadline = host.now() + (timeout or 10)
	local fine = self:forceFlush(timeout)
	self._closed = true -- spans that end from here on are lost
	while not fine and host.wait and host.now() + 1 < deadline do
		(host :: any).wait(1)
		local traces, logs = self:_flushQueue("traces", true), self:_flushQueue("logs", true)
		fine = traces and logs
	end
	local left = #self._queues.traces + #self._queues.logs
	if left > 0 then
		self._dropped += left
		self._warn(`{left} records were lost at shutdown`)
	end
	self._queues = { traces = {}, logs = {} }
	return fine
end

-- Module --------------------------------------------------------------------------

local Otel = {
	VERSION = VERSION,
	SeverityNumber = table.freeze({ TRACE = 1, DEBUG = 5, INFO = 9, WARN = 13, ERROR = 17, FATAL = 21 }),
}

-- Everything that calls Otel.getTracer() and the like shares this one. Until `start`
-- it does nothing, so a module may ask for its tracer before that.
local global = newProvider()

function Otel.getTracer(name: string, version: string?, options: ScopeOptions?): Tracer
	return global:getTracer(name, version, options)
end
function Otel.getMeter(name: string, version: string?, options: ScopeOptions?): Meter
	return global:getMeter(name, version, options)
end
function Otel.getLogger(name: string, version: string?, options: ScopeOptions?): Logger
	return global:getLogger(name, version, options)
end

-- The span of the innermost `withSpan` in this coroutine.
function Otel.getActiveSpan(): Span?
	return active[coroutine.running()]
end

-- A separate provider, for tests and for places other than Roblox.
function Otel.new(host: Host): Provider
	local provider = newProvider()
	provider:_configure(host)
	return provider
end

-- Adds the W3C `traceparent` header, so that your own web service continues the trace.
function Otel.inject(headers: { [string]: any }, from: (Span | SpanContext)?): { [string]: any }
	local context = contextOf(from) or contextOf(active[coroutine.running()])
	if context and context.traceId ~= string.rep("0", 32) then
		headers.traceparent = string.format("00-%s-%s-%02x", context.traceId, context.spanId, context.traceFlags or 0)
	end
	return headers
end

-- Reads `traceparent`. The result can be the `parent` of a span.
function Otel.extract(headers: { [string]: any }): SpanContext?
	for key, value in pairs(headers) do
		if type(key) == "string" and string.lower(key) == "traceparent" and type(value) == "string" then
			local version, traceId: any, spanId: any, flags: any, rest: any = string.match(value, "^(%x%x)%-(%x+)%-(%x+)%-(%x%x)(.*)$")
			if version and version ~= "ff" and #traceId == 32 and #spanId == 16 and not string.find(value, "%u")
				and traceId:find("[^0]") and spanId:find("[^0]") and (rest == "" or (version ~= "00" and rest:sub(1, 1) == "-")) then
				return { traceId = traceId, spanId = spanId, traceFlags = tonumber(flags, 16) :: number % 2, isRemote = true }
			end
		end
	end
	return nil
end

-- A value from the experience's secrets, for `endpoint` and `headers`.
function Otel.secret(name: string, prefix: string?): SecretRef
	return { secret = name, prefix = prefix }
end

-- Starts telemetry for this Roblox server. Call it once, from a server script.
function Otel.start(options: StartOptions): Provider
	assert(type(options) == "table" and type(options.serviceName) == "string" and options.serviceName ~= "", "Otel.start needs a serviceName")
	assert(game, "Otel.start needs Roblox; use Otel.new elsewhere")
	if global._host or global._closed then
		warn("[otel] already started, so this second start does nothing")
		return global
	end
	local HttpService: any = game:GetService("HttpService")
	local RunService = game:GetService("RunService")
	if options.disabled then
		return global
	elseif not RunService:IsServer() then
		warn("[otel] off: only a server script can send telemetry")
		return global
	end

	local function resolve(value: any): any
		if type(value) == "table" then
			local secret = HttpService:GetSecret(value.secret)
			return if value.prefix then secret:AddPrefix(value.prefix) else secret
		end
		return value
	end
	local studio = RunService:IsStudio()
	local base: any, extra: any = options.endpoint, options.headers or {}
	if studio and options.studioEndpoint ~= false then
		base, extra = options.studioEndpoint or "http://localhost:4318", {}
	end
	local urls: { [string]: any } = {}
	local headers: { [string]: any } = { ["Content-Type"] = "application/json" }
	local ready, problem = pcall(function()
		assert(base ~= nil, "no endpoint")
		base = resolve(base)
		local plain: string? = if type(base) == "string" then (string.gsub(base :: string, "/+$", "")) else nil
		for signal in FIELDS do
			local address: any = base
			urls[signal] = if plain then `{plain}/v1/{signal}` else address:AddSuffix(`/v1/{signal}`)
		end
		for name, value in extra do
			headers[name] = resolve(value)
		end
	end)
	if not ready then
		warn(`[otel] off: {problem}`)
		return global
	end

	local resource: Attributes = {
		["service.name"] = options.serviceName,
		["service.version"] = options.serviceVersion or tostring(game.PlaceVersion),
		["service.instance.id"] = if game.JobId:find("[^0-]") then game.JobId else HttpService:GenerateGUID(false),
		["deployment.environment.name"] = if studio then "studio" else "production",
		["telemetry.sdk.name"] = "opentelemetry-luau",
		["telemetry.sdk.language"] = "luau",
		["telemetry.sdk.version"] = VERSION,
		["roblox.universe.id"] = tostring(game.GameId),
		["roblox.place.id"] = tostring(game.PlaceId),
		["roblox.place.version"] = game.PlaceVersion,
	}
	for key, value in options.resource or {} do
		resource[key] = value
	end

	-- DateTime has milliseconds. os.clock adds the finer steps that short spans need.
	local function wall(): number
		return DateTime.now().UnixTimestampMillis / 1000
	end
	local offset = wall() - os.clock()
	local compression = if options.compression == "none" then Enum.HttpCompression.None else Enum.HttpCompression.Gzip
	global:_configure({
		resource = resource,
		sampleRatio = options.sampleRatio,
		warn = warn,
		wait = task.wait,
		now = function()
			local time, real = os.clock() + offset, wall()
			if math.abs(time - real) > 1 then
				offset += real - time
				return real
			end
			return time
		end,
		encode = function(value)
			return HttpService:JSONEncode(value)
		end,
		decode = function(value)
			return HttpService:JSONDecode(value)
		end,
		send = function(body, signal)
			local ok, response = pcall(function()
				return HttpService:RequestAsync({
					Url = urls[signal],
					Method = "POST",
					Headers = headers,
					Body = body,
					Compress = compression,
					Timeout = 10,
				})
			end)
			if not ok then
				return 0, nil, tostring(response)
			end
			return response.StatusCode, response.Headers, response.Body
		end,
	})

	-- Each signal has its own loop, so that a slow answer holds up only itself.
	local function every(seconds: number, run: () -> ())
		task.spawn(function()
			while global:isEnabled() do
				task.wait(seconds)
				if global:isEnabled() then
					run()
				end
			end
		end)
	end
	local exportInterval = math.max(1, options.exportInterval or 5)
	every(exportInterval, function()
		global:_flushQueue("traces")
	end)
	every(exportInterval, function()
		global:_flushQueue("logs")
	end)
	every(math.max(1, options.metricInterval or 60), function()
		global:_flushMetrics()
	end)
	if options.shutdownOnClose ~= false then
		game:BindToClose(function()
			global:shutdown()
		end)
	end
	return global
end

return Otel
