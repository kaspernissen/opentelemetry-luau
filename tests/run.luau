-- lune run tests/run
local serde = require("@lune/serde")
local task = require("@lune/task")
local Otel = require("../src")

local function decode(text) return serde.decode("json", text) end
local function setup(options)
	local h = { time = 1700000000.25, requests = {}, warnings = {}, status = 200, headers = nil, reply = nil }
	local host = {
		resource = { ["service.name"] = "test" },
		now = function() return h.time end,
		encode = function(value) return serde.encode("json", value) end,
		decode = decode,
		send = function(body, signal)
			table.insert(h.requests, { signal = signal, body = decode(body) })
			if h.during then h.during() end
			return h.status, h.headers, h.reply
		end,
		wait = function(seconds) h.time += seconds end,
		warn = function(message) table.insert(h.warnings, message) end,
	}
	for key, value in options or {} do host[key] = value end
	h.otel = Otel.new(host)
	h.tracer = h.otel:getTracer("test", "1.2.3")
	h.meter = h.otel:getMeter("test")
	h.logger = h.otel:getLogger("test")
	return h
end
local PATH = { traces = { "resourceSpans", "scopeSpans", "spans" }, logs = { "resourceLogs", "scopeLogs", "logRecords" }, metrics = { "resourceMetrics", "scopeMetrics", "metrics" } }
local function all(h, signal)
	local out = {}
	for _, request in h.requests do
		if request.signal == signal then
			for _, scope in request.body[PATH[signal][1]][1][PATH[signal][2]] do
				for _, item in scope[PATH[signal][3]] do table.insert(out, item) end
			end
		end
	end
	return out
end
local function one(h, signal, name)
	assert(h.otel:forceFlush(), "flush failed")
	local found
	for _, item in all(h, signal) do if not name or item.name == name then found = item end end
	return assert(found, `no {signal} {name}`)
end
local function attr(item, key)
	for _, a in item.attributes or {} do if a.key == key then return a.value end end
	return nil
end
local function eq(a, b, what)
	if a ~= b then error(`{what or "value"}: expected {b}, got {a}`, 2) end
end

local tests = {}

-- Traces
function tests.span_has_the_otlp_shape()
	local h = setup()
	local parent = h.tracer:startSpan("parent")
	local span = h.tracer:startSpan("child", { kind = "client", parent = parent, attributes = { a = "x", b = true, c = 3, d = 1.5 } })
	h.time += 2
	span:finish(); parent:finish()
	local got = one(h, "traces", "child")
	assert(#got.traceId == 32 and #got.spanId == 16 and got.traceId:match("^%x+$"))
	eq(got.parentSpanId, parent:spanContext().spanId, "parent"); eq(got.traceId, parent:spanContext().traceId, "trace"); eq(got.kind, 3, "kind")
	eq(got.startTimeUnixNano, "1700000000250000000"); eq(got.endTimeUnixNano, "1700000002250000000")
	eq(attr(got, "a").stringValue, "x"); eq(attr(got, "b").boolValue, true); eq(attr(got, "c").intValue, "3"); eq(attr(got, "d").doubleValue, 1.5)
	assert(got.status == nil and got.events == nil and got.links == nil)
	local scope = h.requests[1].body.resourceSpans[1].scopeSpans[1].scope
	assert(scope.name == "test" and scope.version == "1.2.3")
end
function tests.nothing_changes_after_finish()
	local h = setup()
	local span = h.tracer:startSpan("a"); h.time += 1; span:finish()
	h.time += 1
	span:setAttribute("late", 1):setStatus("error", "late"):addEvent("late"):updateName("late"):finish()
	eq(span:isRecording(), false)
	local got = one(h, "traces", "a")
	assert(#all(h, "traces") == 1 and got.attributes == nil and got.status == nil and got.events == nil)
	eq(#span:spanContext().traceId, 32, "the context still works")
end
function tests.status_ok_is_final()
	local h = setup()
	h.tracer:startSpan("a"):setStatus("error", "no"):setStatus("unset"):finish()
	h.tracer:startSpan("b"):setStatus("error", "no"):setStatus("ok", "ignored"):setStatus("error", "again"):finish()
	h.tracer:startSpan("c"):setStatus("wrong"):finish()
	local a, b = one(h, "traces", "a"), one(h, "traces", "b")
	assert(a.status.code == 2 and a.status.message == "no" and b.status.code == 1 and b.status.message == nil)
	assert(one(h, "traces", "c").status == nil and #h.warnings == 1)
end
function tests.events_links_and_exceptions()
	local h = setup()
	local other = h.tracer:startSpan("other")
	h.tracer:startSpan("a", { links = { { context = other, attributes = { why = "x" } } } })
		:addLink(other:spanContext()):addLink(nil):addEvent("tick", { n = 1 }, 1700000001)
		:recordException("Script:1: broke", { ["exception.type"] = "Oops" }):finish()
	local got = one(h, "traces", "a")
	assert(#got.links == 2 and got.links[1].spanId == other:spanContext().spanId and attr(got.links[1], "why").stringValue == "x")
	assert(#got.events == 2 and got.events[1].timeUnixNano == "1700000001000000000" and got.events[2].name == "exception")
	assert(attr(got.events[2], "exception.message").stringValue == "Script:1: broke" and attr(got.events[2], "exception.type").stringValue == "Oops")
	eq(got.status, nil, "an exception alone does not set the status")
end
function tests.limits_count_what_they_drop()
	local h = setup()
	local span = h.tracer:startSpan("a")
	for i = 1, 130 do span:setAttribute(`k{i}`, i); span:addEvent("e"); span:addLink(span) end
	span:setAttribute("k1", "changed"):finish()
	local got = one(h, "traces", "a")
	assert(#got.attributes == 128 and got.droppedAttributesCount == 2 and attr(got, "k1").stringValue == "changed")
	assert(#got.events == 128 and got.droppedEventsCount == 2 and #got.links == 128 and got.droppedLinksCount == 2)
end
function tests.with_span_nests_and_ends()
	local h = setup()
	local a, b = h.tracer:withSpan("outer", function(outer)
		h.tracer:withSpan("inner", { kind = "server" }, function() h.logger:emit({ body = "hi" }) end)
		h.tracer:startSpan("apart", { root = true }):finish()
		eq(Otel.getActiveSpan(), outer, "active")
		return 1, nil
	end)
	assert(a == 1 and b == nil and Otel.getActiveSpan() == nil)
	local outer, inner, apart = one(h, "traces", "outer"), one(h, "traces", "inner"), one(h, "traces", "apart")
	assert(inner.parentSpanId == outer.spanId and inner.kind == 2 and apart.traceId ~= outer.traceId and apart.parentSpanId == nil)
	eq(all(h, "logs")[1].spanId, inner.spanId, "log belongs to the inner span")
end
function tests.with_span_records_and_throws_on()
	local h = setup()
	local problem = {}
	local ok, got = pcall(function() h.tracer:withSpan("a", function() error(problem) end) end)
	assert(not ok and got == problem and Otel.getActiveSpan() == nil, "the same error comes out")
	local span = one(h, "traces", "a")
	assert(span.status.code == 2 and span.events[1].name == "exception" and #attr(span.events[1], "exception.stacktrace").stringValue > 0)
end
function tests.active_span_survives_yields_and_stays_in_its_thread()
	local h = setup()
	local function work(name, seconds)
		return task.spawn(function()
			h.tracer:withSpan(name, function() task.wait(seconds); h.tracer:startSpan(name .. ".child"):finish() end)
		end)
	end
	work("a", 0.05); work("b", 0.02); task.wait(0.15)
	for _, name in { "a", "b" } do eq(one(h, "traces", name .. ".child").parentSpanId, one(h, "traces", name).spanId, name) end
end
function tests.sampling_follows_the_parent()
	local h = setup({ sampleRatio = 0 })
	local span = h.tracer:startSpan("a")
	assert(not span:isRecording() and span:spanContext().traceFlags == 0)
	h.tracer:startSpan("b", { parent = span }):setAttribute("x", 1):finish(); span:finish()
	h.tracer:startSpan("c", { parent = { traceId = string.rep("a", 32), spanId = string.rep("b", 16), traceFlags = 1, isRemote = true } }):finish()
	h.otel:forceFlush()
	assert(#all(h, "traces") == 1 and all(h, "traces")[1].name == "c" and all(h, "traces")[1].flags == 769)
	local half, kept = setup({ sampleRatio = 0.5 }), 0
	for _ = 1, 2000 do kept += if half.tracer:startSpan("a"):isRecording() then 1 else 0 end
	assert(kept > 850 and kept < 1150, kept)
end
function tests.traceparent()
	local h = setup()
	local span = h.tracer:startSpan("a")
	local headers = Otel.inject({}, span)
	eq(headers.traceparent, `00-{span:spanContext().traceId}-{span:spanContext().spanId}-01`)
	local context = Otel.extract({ Traceparent = headers.traceparent })
	assert(context.spanId == span:spanContext().spanId and context.isRemote and context.traceFlags == 1)
	for _, bad in { "", "x", "00-" .. string.rep("0", 32) .. "-" .. string.rep("1", 16) .. "-01", "ff" .. headers.traceparent:sub(3), headers.traceparent .. "-x", headers.traceparent:upper():gsub("%d", "A") } do
		eq(Otel.extract({ traceparent = bad }), nil, bad)
	end
	assert(Otel.extract({ traceparent = "01" .. headers.traceparent:sub(3) .. "-new" }), "a later version may have more")
	assert(next(Otel.inject({})) == nil, "no span, no header")
end

-- Attributes
function tests.odd_values_never_break_a_batch()
	local h = setup()
	h.tracer:startSpan(nil, { attributes = { nan = 0 / 0, inf = -math.huge, big = 2 ^ 60, list = { "a", 1 }, map = { x = { y = true } }, bytes = "a\255b", fn = print, [""] = 1, [5] = 1 } }):finish()
	local got = one(h, "traces")
	eq(attr(got, "nan").doubleValue, "NaN"); eq(attr(got, "inf").doubleValue, "-Infinity"); eq(attr(got, "bytes").stringValue, "a?b")
	assert(attr(got, "big").doubleValue == 2 ^ 60 and attr(got, "list").arrayValue.values[2].intValue == "1")
	eq(attr(got, "map").kvlistValue.values[1].value.kvlistValue.values[1].value.boolValue, true)
	assert(#got.attributes == 6 and #h.warnings == 3)
	h.tracer:startSpan("a", "nonsense"):setAttributes("x"):addEvent():finish("y")
	h.logger:emit(); h.logger:emit({}); h.logger:emit({ body = print, context = 5, attributes = 7, timestamp = "x" })
	h.meter:createCounter(nil):add(1); h.meter:createCounter("c"):add("x"); h.meter:createCounter("c"):add(1, "x")
	h.meter:createHistogram("h", 4):record(nil); h.meter:createObservableGauge("o", nil, "x")
	assert(h.otel:forceFlush())
end
function tests.the_callers_table_is_copied()
	local h = setup()
	local list = { "a" }
	local span = h.tracer:startSpan("a", { attributes = { list = list } })
	list[1] = "b"; span:finish()
	eq(attr(one(h, "traces", "a"), "list").arrayValue.values[1].stringValue, "a")
end

-- Logs
function tests.log_records()
	local h = setup()
	local span = h.tracer:startSpan("a")
	h.logger:emit({ eventName = "door.open", severityNumber = Otel.SeverityNumber.WARN, severityText = "WARN", body = { a = 1 }, attributes = { x = 1 }, context = span, timestamp = 1700000000 })
	local got = one(h, "logs")
	assert(got.eventName == "door.open" and got.severityNumber == 13 and got.severityText == "WARN" and got.body.kvlistValue.values[1].key == "a")
	assert(got.timeUnixNano == "1700000000000000000" and got.observedTimeUnixNano == "1700000000250000000")
	assert(got.traceId == span:spanContext().traceId and got.spanId == span:spanContext().spanId and got.flags == 1)
end

-- Metrics
function tests.sums_gauges_and_histograms()
	local h = setup()
	local counter = h.meter:createCounter("coins", { unit = "{coin}", description = "earned" })
	counter:add(2, { a = 1, b = 2 }); counter:add(3, { b = 2, a = 1 }); counter:add(-1); counter:add(0 / 0)
	local both = h.meter:createUpDownCounter("open"); both:add(5); both:add(-2)
	h.meter:createGauge("heat"):record(1); h.meter:createGauge("heat"):record(7)
	local times = h.meter:createHistogram("time", { unit = "s", advice = { explicitBucketBoundaries = { 1, 5 } } })
	for _, v in { 1, 2, 9 } do times:record(v) end
	h.meter:createHistogram("plain"):record(3)
	h.time += 10
	local coins = one(h, "metrics", "coins")
	assert(coins.unit == "{coin}" and coins.description == "earned" and coins.sum.isMonotonic and coins.sum.aggregationTemporality == 2)
	assert(#coins.sum.dataPoints == 1 and coins.sum.dataPoints[1].asDouble == 5 and coins.sum.dataPoints[1].startTimeUnixNano == "1700000000250000000")
	local open = one(h, "metrics", "open").sum
	assert(open.isMonotonic == false and open.dataPoints[1].asDouble == 3)
	eq(one(h, "metrics", "heat").gauge.dataPoints[1].asDouble, 7)
	local point = one(h, "metrics", "time").histogram.dataPoints[1]
	assert(point.count == "3" and point.sum == 12 and point.min == 1 and point.max == 9 and table.concat(point.bucketCounts, ",") == "1,1,1")
	eq(#one(h, "metrics", "plain").histogram.dataPoints[1].explicitBounds, 15)
end
function tests.observables_report_only_what_they_see_now()
	local h = setup()
	local seen = { a = 1, b = 2 }
	local gauge = h.meter:createObservableGauge("players", nil, function(observe)
		for key, value in seen do observe(value, { key = key }) end
	end)
	eq(#one(h, "metrics", "players").gauge.dataPoints, 2)
	seen.b = nil; h.requests = {}
	eq(#one(h, "metrics", "players").gauge.dataPoints, 1)
	gauge:addCallback(function() error("no") end)
	assert(h.otel:forceFlush() and #h.warnings == 1, "a broken callback stops nothing")
	h.meter:createObservableCounter("total", nil, function(observe) observe(40) end)
	one(h, "metrics", "total")
	eq(one(h, "metrics", "total").sum.dataPoints[1].asDouble, 40, "observed totals are not added up")
end
function tests.instrument_names()
	local h = setup()
	eq(h.meter:createCounter("Same"), h.meter:createCounter("same"), "names ignore case")
	h.meter:createGauge("same"):record(5); h.meter:createCounter("1bad"):add(1); h.meter:createCounter("has space"):add(1)
	h.meter:createCounter("same"):add(1); h.otel:forceFlush()
	assert(#all(h, "metrics") == 1 and #h.warnings == 3)
end
function tests.too_many_series_are_counted_together()
	local h = setup()
	local counter = h.meter:createCounter("c")
	for i = 1, 2500 do counter:add(1, { i = i }) end
	counter:add(1, { i = 5 })
	local points, rest = one(h, "metrics", "c").sum.dataPoints, nil
	for _, point in points do if attr(point, "otel.metric.overflow") then rest = point end end
	assert(#points == 2000 and rest.asDouble == 501 and attr(rest, "otel.metric.overflow").boolValue == true)
end

-- Sending
function tests.scopes_are_grouped()
	local h = setup()
	h.tracer:startSpan("a"):finish(); h.otel:getTracer("two", nil, { schemaUrl = "https://x/1" }):startSpan("b"):finish(); h.tracer:startSpan("c"):finish()
	eq(h.otel:getTracer("test", "1.2.3"), h.tracer, "same scope, same tracer")
	h.otel:forceFlush()
	local scopes = h.requests[1].body.resourceSpans[1].scopeSpans
	assert(#h.requests == 1 and #scopes == 2 and #scopes[1].spans == 2 and scopes[2].schemaUrl == "https://x/1")
end
function tests.only_passing_problems_are_tried_again()
	for _, status in { 0, 408, 429, 502, 503, 504 } do
		local h = setup(); h.status = status
		h.tracer:startSpan("a"):finish(); assert(not h.otel:forceFlush())
		h.status = 200; assert(h.otel:forceFlush() and #all(h, "traces") == 2 and h.otel:getDroppedCount() == 0, status)
	end
	for _, status in { 400, 401, 404, 413, 500 } do
		local h = setup(); h.status = status
		h.tracer:startSpan("a"):finish(); assert(not h.otel:forceFlush())
		assert(h.otel:forceFlush() and #h.requests == 1 and h.otel:getDroppedCount() == 1 and #h.warnings == 1, status)
	end
end
function tests.waits_longer_each_time_then_gives_up()
	local h = setup(); h.status = 503
	h.tracer:startSpan("a"):finish()
	local start, tries = h.time, {}
	for _ = 1, 2000 do
		h.time += 1
		local before = #h.requests
		h.otel:_flushQueue("traces")
		if #h.requests > before then table.insert(tries, h.time - start) end
	end
	eq(#tries, 10, "attempts")
	local first, last = tries[2] - tries[1], tries[10] - tries[9]
	assert(first >= 4 and first <= 7 and last >= 48 and last <= 73, `{first} {last}`)
	assert(h.otel:getDroppedCount() == 1 and #h.warnings == 2)
end
function tests.retry_after_is_followed()
	local h = setup(); h.status = 429; h.headers = { ["Retry-After"] = "120" }
	h.tracer:startSpan("a"):finish(); h.otel:_flushQueue("traces")
	h.status = 200; h.time += 119; h.otel:_flushQueue("traces"); eq(#h.requests, 1)
	h.time += 1; h.otel:_flushQueue("traces"); eq(#h.requests, 2)
end
function tests.partial_success_is_not_sent_again()
	local h = setup(); h.reply = '{"partialSuccess":{"rejectedSpans":"1","errorMessage":"too old"}}'
	h.tracer:startSpan("a"):finish(); h.tracer:startSpan("b"):finish()
	assert(h.otel:forceFlush() and h.otel:forceFlush() and #h.requests == 1 and h.otel:getDroppedCount() == 1 and h.warnings[1]:find("too old"))
end
function tests.queue_and_batches_are_bounded()
	local h = setup({ maxQueue = 5, maxBatch = 2 })
	for _ = 1, 7 do h.tracer:startSpan("a"):finish() end
	eq(h.otel:getDroppedCount(), 2)
	assert(h.otel:forceFlush() and #h.requests == 3 and #all(h, "traces") == 5)
	-- What arrives during a failed request does not make the queue too long.
	h.status = 503; h.tracer:startSpan("old"):finish()
	h.during = function() h.during = nil; for _ = 1, 5 do h.tracer:startSpan("new"):finish() end end
	h.otel:forceFlush(); h.status = 200; h.requests = {}; h.otel:forceFlush()
	assert(#all(h, "traces") == 5 and all(h, "traces")[1].name == "old" and h.otel:getDroppedCount() == 3)
end
function tests.never_two_requests_at_once_for_a_signal()
	local h = setup(); local inside, most = 0, 0
	h.during = function() inside += 1; most = math.max(most, inside); h.otel:_flushQueue("traces"); inside -= 1 end
	h.tracer:startSpan("a"):finish(); h.otel:forceFlush(); eq(most, 1)
end
function tests.a_throwing_host_is_survived()
	local h = setup({ send = function() error("boom") end }); h.tracer:startSpan("a"):finish()
	assert(not h.otel:forceFlush() and h.warnings[1]:find("boom"))
	local e = setup({ encode = function() error("bad") end }); e.tracer:startSpan("a"):finish()
	assert(not e.otel:forceFlush() and e.otel:getDroppedCount() == 1)
end
function tests.shutdown_sends_and_stops()
	local h = setup()
	local counter = h.meter:createCounter("c"); counter:add(1); h.tracer:startSpan("a"):finish(); h.logger:emit({ body = "x" })
	local open = h.tracer:startSpan("open")
	assert(h.otel:shutdown() and #h.requests == 3 and not h.otel:shutdown() and not h.otel:isEnabled())
	open:finish(); h.tracer:startSpan("b"):finish(); h.logger:emit({ body = "y" }); counter:add(1); h.otel:forceFlush()
	eq(#all(h, "traces"), 1); eq(#all(h, "logs"), 1)
end
function tests.shutdown_tries_again_but_not_forever()
	local h = setup(); h.status = 503; h.tracer:startSpan("a"):finish()
	h.during = function() if #h.requests == 3 then h.status = 200 end end
	assert(h.otel:shutdown() and #h.requests == 3)
	for _, timeout in { 5, 30 } do
		local g = setup(); g.status = 503; g.tracer:startSpan("a"):finish(); local start = g.time
		assert(not g.otel:shutdown(timeout) and g.time - start <= timeout and g.otel:getDroppedCount() == 1, timeout)
	end
end
function tests.before_start_everything_is_silent()
	local tracer = Otel.getTracer("early")
	local span = tracer:startSpan("a"):setAttribute("x", 1); span:finish()
	assert(not span:isRecording() and span:spanContext().traceId == string.rep("0", 32))
	local parent = { traceId = string.rep("a", 32), spanId = string.rep("b", 16), traceFlags = 1 }
	eq(tracer:startSpan("a", { parent = parent }):spanContext(), parent, "context is passed on")
	eq(tracer:withSpan("a", function() return 5 end), 5)
	Otel.getLogger("early"):emit({ body = "x" }); Otel.getMeter("early"):createCounter("c"):add(1)
	assert(not pcall(Otel.start, {}), "a missing name is told at once")
end

local failed = 0
for name, test in tests do
	local ok, problem = xpcall(test, function(e) return `{e}\n{debug.traceback()}` end)
	if ok then print("ok   " .. name) else failed += 1; print(`FAIL {name}: {problem}`) end
end
if failed > 0 then error(`{failed} failed`) end
