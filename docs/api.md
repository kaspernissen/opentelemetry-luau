# API reference

All types are exported from the module, so `local span: Otel.Span` works in strict mode.

- [Module](#module)
- [Provider](#provider)
- [Tracer](#tracer)
- [Span](#span)
- [Logger](#logger)
- [Meter and instruments](#meter-and-instruments)
- [Attributes](#attributes)
- [Time](#time)

## Module

| Function | |
|---|---|
| `Otel.start(options): Provider` | Starts telemetry for this server. See [configuration](configuration.md). Throws when `serviceName` is missing. A second call warns and changes nothing. |
| `Otel.getTracer(name, version?, options?): Tracer` | From the shared provider that `start` sets up. Works before `start`; what is recorded before then is not kept. |
| `Otel.getMeter(name, version?, options?): Meter` | The same for metrics. |
| `Otel.getLogger(name, version?, options?): Logger` | The same for logs. |
| `Otel.getActiveSpan(): Span?` | The span of the innermost `withSpan` in this coroutine. |
| `Otel.secret(name, prefix?): SecretRef` | A value from the experience's secrets, for `endpoint` and `headers`. |
| `Otel.inject(headers, from?): headers` | Adds `traceparent` for `from`, or for the active span. Changes and returns the same table. |
| `Otel.extract(headers): SpanContext?` | Reads `traceparent`. Returns nil when it is missing or not valid. |
| `Otel.new(host): Provider` | A separate provider with its own transport. See [outside Roblox](configuration.md#outside-roblox). |
| `Otel.SeverityNumber` | `TRACE` 1, `DEBUG` 5, `INFO` 9, `WARN` 13, `ERROR` 17, `FATAL` 21 |
| `Otel.VERSION` | The version of the library. |

`name` says which code is recording, such as the name of your game or of a library. It becomes the instrumentation scope. `options` may have `schemaUrl` and `attributes` for the scope. The same name, version and schema URL give the same object.

## Provider

| Method | |
|---|---|
| `getTracer`, `getMeter`, `getLogger` | As above, for this provider. |
| `isEnabled(): boolean` | False before `start`, when it could not start, and after `shutdown`. |
| `getDroppedCount(): number` | Spans and logs that were lost since the start, plus everything the receiver refused in part. |
| `forceFlush(timeout?): boolean` | Sends everything now. Returns true when all of it arrived. Yields. |
| `shutdown(timeout?): boolean` | Sends everything, tries again until the timeout, then stops for good. Yields. |

Timeouts are in seconds, 10 by default. A request that has already begun may take up to 10 seconds more.

## Tracer

### `tracer:startSpan(name, options?): Span`

| Option | Default | |
|---|---|---|
| `parent` | the active span | A span or a span context |
| `root` | `false` | `true` starts a new trace |
| `kind` | `"internal"` | `"internal"`, `"server"`, `"client"`, `"producer"` or `"consumer"` |
| `attributes` | none | |
| `links` | none | A list of `{ context = spanOrContext, attributes = {} }` |
| `startTime` | now | Unix seconds |

Use `"client"` for calls out of the server, such as data stores and web requests.

### `tracer:withSpan(name, options?, fn): ...`

Starts a span, makes it active, calls `fn(span)`, ends the span and returns what `fn` returned. `fn` may yield.

If `fn` throws, the span gets an `exception` event with the message and the stack trace, its status becomes `error`, and the same error is thrown on.

## Span

Every method except `spanContext`, `isRecording` and `finish` returns the span, so calls can be chained. After `finish`, and on a span that is not sampled, they do nothing.

| Method | |
|---|---|
| `setAttribute(key, value)` | A second call with the same key replaces the value. |
| `setAttributes(attributes)` | |
| `addEvent(name, attributes?, time?)` | Something that happened during the span. |
| `addLink(target, attributes?)` | Points at a related span, often in another trace. |
| `setStatus(code, description?)` | `"ok"` or `"error"`. The description is kept for errors only. `"ok"` is final. |
| `recordException(problem, attributes?)` | Adds an `exception` event. Call `setStatus("error")` too if the whole operation failed. |
| `updateName(name)` | |
| `isRecording(): boolean` | False after `finish`, when not sampled, and before `start`. |
| `spanContext(): SpanContext` | `traceId`, `spanId`, `traceFlags` and `isRemote`. Also works after `finish`. |
| `finish(endTime?)` | Ends the span and queues it. Later calls do nothing. |

## Logger

### `logger:emit(record)`

| Field | Default | |
|---|---|---|
| `body` | none | Text, or any [attribute value](#attributes) |
| `eventName` | none | Makes it an event |
| `severityNumber` | none | From `Otel.SeverityNumber`, or any number from 1 to 24 |
| `severityText` | none | The name your game uses for the level |
| `attributes` | none | |
| `context` | the active span | The span it belongs to, or its context |
| `timestamp` | now | When it happened |
| `observedTimestamp` | now | When it was noticed |

## Meter and instruments

`meter:createCounter(name, options?)` and the other `create` functions take the same options:

| Option | |
|---|---|
| `unit` | A [UCUM](https://ucum.org/) unit such as `s` or `By`, or a word in braces such as `{coin}` |
| `description` | |
| `advice.explicitBucketBoundaries` | Histograms only: the upper limits of the buckets. Default: 0, 5, 10, 25, 50, 75, 100, 250, 500, 750, 1000, 2500, 5000, 7500, 10000 |

A name starts with a letter, has at most 255 letters, digits, `_`, `.`, `-` and `/`, and ignores case. Another name gives an instrument that does nothing, with a warning. Creating the same instrument twice gives the first one.

| Instrument | Method |
|---|---|
| Counter | `add(value, attributes?)`, where `value` is not negative |
| UpDownCounter | `add(value, attributes?)` |
| Histogram | `record(value, attributes?)` |
| Gauge | `record(value, attributes?)` |
| Observable instruments | `addCallback(callback)` |

The observable `create` functions also take a callback as their last argument. A callback is called as `callback(observe)` before each export, and calls `observe(value, attributes?)` once for each series. Series it does not mention are left out of that export. For an observable counter, observe the total so far, not the change. Callbacks should not yield.

Values must be finite numbers; others are ignored with a warning.

## Attributes

A table from text to a value. Values are text, numbers, booleans, lists, and tables with text keys, up to eight levels deep. They are copied when you pass them.

| Value | Sent as |
|---|---|
| A whole number below 2^53 | integer |
| Another number | double, also NaN and infinity |
| Text that is not valid UTF-8 | text with `?` for the bytes above 127 |
| An Instance, Vector3, EnumItem, function and so on | not sent, with a warning |

Turn Roblox types into text or numbers yourself, for example `tostring(material)` or `position.X`. Use the names of the [semantic conventions](https://opentelemetry.io/docs/specs/semconv/) where one fits.

## Time

Every time is a number of seconds since 1970 and may have a fraction. `DateTime.now().UnixTimestampMillis / 1000` is the current one. `os.clock()` and `time()` count from something else and do not work here.
