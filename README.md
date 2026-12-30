# opentelemetry-luau

OpenTelemetry for Roblox: traces, logs and metrics from your Luau game to any OTLP backend.

This is a community project. It is not part of the OpenTelemetry project. The API follows the [OpenTelemetry specification](https://opentelemetry.io/docs/specs/otel/), and may still change before 1.0.

## Install

It is one ModuleScript. Put it where only the server sees it, such as ServerScriptService.

- **Rojo:** clone this repository and point your project file at it: `"OpenTelemetry": { "$path": "../opentelemetry-luau/src" }`
- **Studio:** make a ModuleScript named `OpenTelemetry` and paste in [`src/init.luau`](src/init.luau).

Then turn on Allow HTTP Requests in Studio (File > Experience Settings > Security).

## Use

```lua
local Otel = require(script.Parent.OpenTelemetry)

Otel.start({
	serviceName = "my-game",
	endpoint = Otel.secret("otlp_endpoint"),
	headers = { Authorization = Otel.secret("otlp_token", "Bearer ") },
})

local tracer = Otel.getTracer("my-game")

tracer:withSpan("round", function(span)
	span:setAttribute("game.map", "volcano")
	playRound()
end)
```

Call `start` once, in a server script. Other scripts only need `Otel.getTracer(...)`, and may ask for it before `start` has run. From then on the library sends by itself, and once more when the server closes.

**In Studio** it sends to `http://localhost:4318`, without your headers. This prints everything you send:

    docker run --rm -p 127.0.0.1:4318:4318 otel/opentelemetry-collector:latest

**In the published game** it sends to `endpoint`. Store the address and the token as [secrets](https://create.roblox.com/docs/cloud-services/secrets) in the Creator Dashboard. The endpoint is the base URL without a slash at the end, such as `https://otlp.example.com`; `/v1/traces`, `/v1/logs` and `/v1/metrics` are added. Without the secrets the game runs as usual and sends nothing.

[`examples/basic`](examples/basic) is a small game that uses all three signals.

### Traces

```lua
local round = tracer:startSpan("round", { root = true, attributes = { ["game.map"] = "volcano" } })
local shot = tracer:startSpan("shot", { parent = round, kind = "internal" })
shot:setStatus("error", "missed"):finish()
round:finish()
```

`withSpan` makes its span active: spans and logs made inside belong to it, and it ends when the function does. An error is recorded and thrown on. Active means active in that coroutine, so inside `task.spawn` or an event handler pass `parent` yourself.

Spans have `setAttribute`, `setAttributes`, `addEvent`, `addLink`, `setStatus`, `recordException`, `updateName`, `isRecording`, `spanContext` and `finish`.

### Logs and events

```lua
Otel.getLogger("my-game"):emit({
	eventName = "door.opened", -- leave out for an ordinary log
	severityNumber = Otel.SeverityNumber.INFO,
	body = "The door opened",
	attributes = { ["game.door"] = "north" },
	context = round, -- the span it belongs to
})
```

### Metrics

```lua
local meter = Otel.getMeter("my-game")

local coins = meter:createCounter("game.coins", { unit = "{coin}" })
coins:add(5, { source = "chest" })

local lap = meter:createHistogram("game.lap.duration", {
	unit = "s",
	advice = { explicitBucketBoundaries = { 20, 30, 40, 60 } },
})
lap:record(31.8)

meter:createObservableGauge("game.players", { unit = "{player}" }, function(observe)
	observe(#Players:GetPlayers())
end)
```

There are also `createUpDownCounter`, `createGauge`, `createObservableCounter` and `createObservableUpDownCounter`.

### Your own web service

`Otel.inject(headers, span)` adds the W3C `traceparent` header to a request, so that the service it calls continues the trace. `Otel.extract(headers)` reads one.

## Options

| `Otel.start` | Default | |
|---|---|---|
| `serviceName` | required | |
| `serviceVersion` | the place version | |
| `endpoint` | none | A URL or `Otel.secret(name)` |
| `headers` | none | Values are text or `Otel.secret(name, prefix)` |
| `studioEndpoint` | `http://localhost:4318` | `false` makes Studio use `endpoint` and `headers` |
| `resource` | | Attributes to add to, or replace, the ones below |
| `sampleRatio` | `1` | Share of new traces to keep |
| `exportInterval` | `5` | Seconds between sending spans and logs |
| `metricInterval` | `60` | Seconds between sending metrics |
| `compression` | `"gzip"` | or `"none"` |
| `shutdownOnClose` | `true` | `false` when you call `shutdown()` yourself, for instance after ending your spans in `BindToClose` |
| `disabled` | `false` | |

`start` returns the provider, with `forceFlush(timeout?)`, `shutdown(timeout?)`, `isEnabled()` and `getDroppedCount()`.

Set for you: `service.instance.id` (the server's JobId), `deployment.environment.name` (`studio` or `production`), `roblox.universe.id`, `roblox.place.id`, `roblox.place.version` and `telemetry.sdk.*`.

## Good to know

- **Privacy:** the library sends nothing about players. Keep names and user ids out of your attributes too.
- **Requests:** Roblox allows 500 a minute per server. With the defaults this library uses about 25, more when a queue holds over 256 records.
- **Failures:** your game never sees an error from the library after `start`. It tries again after no answer and after 408, 429, 502, 503 and 504, waiting longer each time or as long as `Retry-After` says. Other answers mean the data is dropped. Problems show up in the output with `[otel]`.
- **Limits:** 2048 waiting records for each of spans and logs, 128 attributes, events and links per span, and 2000 attribute combinations per metric. What is over that is dropped or counted together.

## Compared to the specification

| | Here |
|---|---|
| End a span | `span:finish()`, because `end` is a reserved word in Luau |
| Start an active span | `tracer:withSpan(name, options?, fn)`, which also ends the span |
| Kinds and status codes | text: `"client"`, `"error"` |
| Times | Unix seconds, with fractions |
| Protocol | OTLP/HTTP with JSON only |
| User-Agent | Roblox sets it, so the exporter cannot name itself |
| Not there yet | views, exemplars, delta temporality, baggage, tracestate, custom processors and exporters |

## Outside Roblox

`Otel.new(host)` takes a clock, a JSON encoder and a function that sends, and returns a provider. The tests use it to run in [Lune](https://github.com/lune-org/lune):

    scripts/check.sh

## License

[Apache 2.0](LICENSE)
