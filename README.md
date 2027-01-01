# opentelemetry-luau

[![CI](https://github.com/kaspernissen/opentelemetry-luau/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/kaspernissen/opentelemetry-luau/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

[OpenTelemetry](https://opentelemetry.io/) for Roblox: traces, logs and metrics from your Luau game to any backend that takes OTLP.

> [!NOTE]
> This is a community project. It is not maintained or endorsed by the OpenTelemetry project.

[Getting started](#getting-started) •
[Traces](#traces) •
[Logs](#logs-and-events) •
[Metrics](#metrics) •
[API reference](docs/api.md) •
[Configuration](docs/configuration.md) •
[Specification compliance](docs/specification.md) •
[Example](examples/basic)

## Overview

OpenTelemetry is an open standard for measuring what software does. You add it to your code once, and choose or change the tool that shows the data without touching the code again. This library brings it to Roblox game servers:

- **Traces** show what happened and in which order: a round, the shots in it, and the data store call that took four seconds.
- **Logs and events** record single moments, connected to the trace they happened in.
- **Metrics** count and measure over time: players, coins earned, server frame time.

It is a single ModuleScript with no dependencies. It has the API, the SDK and an OTLP exporter, collects in the background, and sends in batches with compression.

## Project status

| Signal  | API and SDK | OTLP exporter |
|---------|-------------|---------------|
| Traces  | Development | Development   |
| Metrics | Development | Development   |
| Logs    | Development | Development   |

The API follows the [OpenTelemetry specification](https://opentelemetry.io/docs/specs/otel/) and may still change before 1.0. [Specification compliance](docs/specification.md) lists what is supported, what is missing and where Luau forces a difference. [VERSIONING.md](VERSIONING.md) says what you can rely on between versions.

### Compatibility

| Where | Supported |
|---|---|
| Roblox game servers | Yes |
| Roblox Studio, while playing | Yes |
| Roblox clients (LocalScripts) | No. Roblox lets only the server make HTTP requests. Send a RemoteEvent and record it on the server. |
| [Lune](https://github.com/lune-org/lune) and other Luau runtimes | Yes, with [your own transport](docs/configuration.md#outside-roblox) |

## Getting started

### Installation

Put the library where only the server sees it, such as ServerScriptService.

**With Rojo**, clone this repository next to your game and add it to your project file:

```json
"ServerScriptService": {
  "OpenTelemetry": { "$path": "../opentelemetry-luau/src" }
}
```

**In Studio**, make a ModuleScript named `OpenTelemetry` in ServerScriptService and paste in the contents of [`src/init.luau`](src/init.luau).

Then turn on **Allow HTTP Requests** in Studio, under File > Experience Settings > Security.

### Start it

Call `start` once, in a server script:

```lua
local ServerScriptService = game:GetService("ServerScriptService")
local Otel = require(ServerScriptService.OpenTelemetry)

Otel.start({
	serviceName = "my-game",
	endpoint = Otel.secret("otlp_endpoint"),
	headers = { Authorization = Otel.secret("otlp_token", "Bearer ") },
})
```

Any server script can then ask for a tracer, meter or logger. The order does not matter: a module may ask before `start` has run.

```lua
local tracer = Otel.getTracer("my-game")

tracer:withSpan("round", function(span)
	span:setAttribute("game.map", "volcano")
	playRound()
end)
```

### See it on your computer

In Studio, telemetry goes to `http://localhost:4318`, without your headers. Start an [OpenTelemetry Collector](https://opentelemetry.io/docs/collector/) there, with a `collector.yaml` that prints all it receives:

```yaml
receivers:
  otlp:
    protocols:
      http: { endpoint: 0.0.0.0:4318 }
exporters:
  debug: { verbosity: detailed }
service:
  pipelines:
    traces: { receivers: [otlp], exporters: [debug] }
    metrics: { receivers: [otlp], exporters: [debug] }
    logs: { receivers: [otlp], exporters: [debug] }
```

```sh
docker run --rm -p 127.0.0.1:4318:4318 \
  -v "$PWD/collector.yaml:/etc/otelcol/config.yaml:ro" \
  otel/opentelemetry-collector:latest
```

Press Play in Studio. Spans and logs show up within five seconds, metrics within a minute.

### Send it from the published game

Roblox servers send straight to your backend. Keep its address and token out of your code with [secrets](https://create.roblox.com/docs/cloud-services/secrets):

1. Open your experience in the [Creator Dashboard](https://create.roblox.com/) and go to Secrets.
2. Create `otlp_endpoint` with the base URL of your OTLP/HTTP endpoint, such as `https://otlp.example.com`, without a slash at the end. The library adds `/v1/traces`, `/v1/metrics` and `/v1/logs`.
3. Create `otlp_token` with the token. For both, set the domain to the host of the endpoint.
4. Publish the game.

If a secret is missing, the server prints `[otel] off:` with the reason, and the game runs as usual.

## Traces

A trace is a tree of spans. Each span has a name, a start, an end and attributes.

```lua
local round = tracer:startSpan("round", {
	root = true,
	attributes = { ["game.map"] = "volcano" },
})

local shot = tracer:startSpan("shot", { parent = round })
shot:setAttribute("game.weapon", "bow")
shot:setAttribute("game.shot.outcome", "miss")
shot:finish()

round:finish()
```

A miss is a normal result of playing, so it is an attribute. Keep `setStatus("error")` for when the game itself fails, such as a data store call that gave up. Otherwise your error rate measures how well people aim.

`withSpan` does the bookkeeping for you. The span is active while the function runs, so spans and logs made inside belong to it. It ends when the function does, and an error is recorded on the span and then thrown on.

```lua
local data = tracer:withSpan("load player", { kind = "client" }, function()
	return store:GetAsync(key)
end)
```

A span is active in the coroutine that made it. Inside `task.spawn`, `task.delay` or an event handler, pass `parent` yourself:

```lua
tracer:withSpan("round", function(round)
	task.spawn(function()
		tracer:startSpan("spawn enemies", { parent = round }):finish()
	end)
end)
```

A span is only sent when it ends. For something long, such as a visit of an hour, consider several shorter traces that point at each other with `addLink`.

## Logs and events

```lua
local logger = Otel.getLogger("my-game")

logger:emit({
	severityNumber = Otel.SeverityNumber.WARN,
	severityText = "WARN",
	body = "The map took long to load",
	attributes = { ["game.map"] = "volcano" },
})
```

A record with an `eventName` is an event: something that happened at one moment and has a fixed shape. Pass `context` to say which span it belongs to, or leave it out inside `withSpan`.

```lua
logger:emit({
	eventName = "game.door.opened",
	attributes = { ["game.door"] = "north" },
	context = round,
})
```

## Metrics

Make an instrument once and use it for as long as the server runs.

```lua
local meter = Otel.getMeter("my-game")

local coins = meter:createCounter("game.coins", {
	unit = "{coin}",
	description = "Coins that players collected",
})
coins:add(5, { ["game.coin.source"] = "chest" })

local lap = meter:createHistogram("game.lap.duration", {
	unit = "s",
	advice = { explicitBucketBoundaries = { 20, 30, 40, 60, 90 } },
})
lap:record(31.8)
```

An observable instrument asks for its value just before metrics are sent:

```lua
meter:createObservableGauge("game.players", { unit = "{player}" }, function(observe)
	observe(#game:GetService("Players"):GetPlayers())
end)
```

| Instrument | For | Example |
|---|---|---|
| `createCounter` | What only goes up | coins earned |
| `createUpDownCounter` | What goes up and down | open doors |
| `createHistogram` | How values are spread | lap time |
| `createGauge` | The latest value | temperature |
| `createObservableCounter`, `createObservableUpDownCounter`, `createObservableGauge` | The same, read when needed | players online |

Every combination of attributes is its own time series, so give attributes few possible values. The name of a map is fine. A player, a position or a time is not.

## Your own web service

`inject` adds the W3C [`traceparent`](https://www.w3.org/TR/trace-context/) header, so that a service you call continues the same trace:

```lua
tracer:withSpan("POST /scores", { kind = "client" }, function(span)
	local response = HttpService:RequestAsync({
		Url = "https://api.example.com/scores",
		Method = "POST",
		Headers = Otel.inject({ ["Content-Type"] = "application/json" }),
		Body = HttpService:JSONEncode({ score = 10 }),
	})
	span:setAttribute("http.response.status_code", response.StatusCode)
end)
```

`Otel.extract(headers)` does the reverse and gives you a `parent`.

## Players and privacy

The library adds nothing about players to your telemetry. It adds the server, the place and the version, as listed under [resource](docs/configuration.md#resource).

What you add is up to you. Leave out usernames, display names, user ids and chat, and remember that error messages can hold them: a failed data store call may name its key. To follow one visit, use a random id from `HttpService:GenerateGUID(false)`.

## What it costs your game

- **Requests:** Roblox allows [500 a minute](https://create.roblox.com/docs/cloud-services/http-service) for each server. The library uses 25 at most with the default settings, and more only when over 256 spans or logs come in within five seconds.
- **Waiting:** recording never yields and never sends. Requests are made in the background.
- **Memory:** at most 2048 spans and 2048 logs wait to be sent. What comes after that is dropped and counted.
- **Errors:** after `start`, no function in the library throws an error. Mistakes and failed requests show up in the output, starting with `[otel]`.

A busy game can keep a share of its traces with `sampleRatio`. See [configuration](docs/configuration.md).

## Troubleshooting

| Output | What to do |
|---|---|
| `[otel] off: no endpoint` | `start` has no `endpoint`, and this is not Studio. |
| `[otel] off: ...` with something about a secret | The secret does not exist, or has another name. |
| `Http requests are not enabled` | Turn on Allow HTTP Requests in the experience settings. |
| `could not be sent (no answer ...)` in Studio | Nothing listens on port 4318. Start a collector, or set `disabled = true`. |
| `were refused (status 401)` or `403` | The token is wrong, or lacks its prefix, such as `Bearer `. |
| `were refused (status 404)` | The endpoint should be the base URL, without `/v1/traces`. |
| `the queue is full` | You record more than can be sent. Lower `sampleRatio`. |
| No output and no data | Check that `start` runs in a server script. Spans are only sent when they end. |

## Documentation

- [API reference](docs/api.md): every function
- [Configuration](docs/configuration.md): options, resource, sending, shutdown, use outside Roblox
- [Specification compliance](docs/specification.md): what is supported and what is not
- [Example game](examples/basic): all three signals in about 60 lines
- [Changelog](CHANGELOG.md) and [versioning](VERSIONING.md)

New to OpenTelemetry? Read [What is OpenTelemetry?](https://opentelemetry.io/docs/what-is-opentelemetry/) and [Signals](https://opentelemetry.io/docs/concepts/signals/) first.

## Contributing

Bug reports, ideas and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) explains how to run the tests and what to keep in mind. Report security problems as described in [SECURITY.md](SECURITY.md).

## License

[Apache License 2.0](LICENSE)
