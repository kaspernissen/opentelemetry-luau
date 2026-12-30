# Configuration

Roblox has no environment variables, so everything is set in `Otel.start`. The last column names the OpenTelemetry variable that means the same.

| Option | Default | | Like |
|---|---|---|---|
| `serviceName` | required | The name of your game in your telemetry | `OTEL_SERVICE_NAME` |
| `serviceVersion` | the place version | | |
| `endpoint` | none | Base URL, as text or `Otel.secret(name)` | `OTEL_EXPORTER_OTLP_ENDPOINT` |
| `headers` | none | Values are text or `Otel.secret(name, prefix?)` | `OTEL_EXPORTER_OTLP_HEADERS` |
| `studioEndpoint` | `"http://localhost:4318"` | Where Studio sends, without `headers`. `false` makes Studio use `endpoint` and `headers` | |
| `resource` | none | Attributes that describe this server | `OTEL_RESOURCE_ATTRIBUTES` |
| `sampleRatio` | `1` | Share of new traces to keep, from 0 to 1 | `OTEL_TRACES_SAMPLER_ARG` |
| `exportInterval` | `5` | Seconds between sending spans and logs, at least 1 | `OTEL_BSP_SCHEDULE_DELAY` |
| `metricInterval` | `60` | Seconds between sending metrics, at least 1 | `OTEL_METRIC_EXPORT_INTERVAL` |
| `compression` | `"gzip"` | or `"none"` | `OTEL_EXPORTER_OTLP_COMPRESSION` |
| `shutdownOnClose` | `true` | Send what is left when the server closes | |
| `disabled` | `false` | Record and send nothing | `OTEL_SDK_DISABLED` |

## Endpoint and secrets

`endpoint` is a base URL. `/v1/traces`, `/v1/metrics` and `/v1/logs` are added to it. A slash at the end of a plain URL is removed, but the library cannot see inside a secret, so leave it out there.

Roblox does not allow ports below 1024 except 80 and 443, nor port 1194.

Secrets are only available on live servers. To use them in Studio, with `studioEndpoint = false`, add them as [local secrets](https://create.roblox.com/docs/cloud-services/secrets#local-secrets).

To send to several places, or to change or filter data on the way, send to an [OpenTelemetry Collector](https://opentelemetry.io/docs/collector/) that you host.

## Resource

The resource describes where telemetry comes from, and is the same for everything one server sends.

| Attribute | Value |
|---|---|
| `service.name` | `serviceName` |
| `service.version` | `serviceVersion`, or the place version |
| `service.instance.id` | the JobId of the server, or a random id in Studio |
| `deployment.environment.name` | `studio` or `production` |
| `roblox.universe.id` | the experience |
| `roblox.place.id` | the place |
| `roblox.place.version` | the published version |
| `telemetry.sdk.name`, `.language`, `.version` | `opentelemetry-luau`, `luau` and the library version |

`resource` adds to these or replaces them:

```lua
Otel.start({
	serviceName = "my-game",
	endpoint = Otel.secret("otlp_endpoint"),
	resource = {
		["deployment.environment.name"] = if game.PlaceId == 1234 then "test" else "production",
		["game.mode"] = "ranked",
	},
})
```

## Sampling

With `sampleRatio = 0.1`, one in ten new traces is kept. A span with a parent follows its parent, so a trace is kept whole or not at all. This works across services too: the decision travels in `traceparent`. Logs and metrics are not sampled.

## Sending

Spans and logs wait in a queue, and go out every `exportInterval` in batches of 256. Metrics are totals since the server started, so the next request makes up for one that failed.

| Answer | What happens |
|---|---|
| 2xx | Done. If the receiver refused some of the records, they are counted as dropped and not sent again. |
| No answer, 408, 429, 502, 503, 504 | The batch goes back in front of the queue. The next try is after about 5 seconds, then 10, 20, 40 and from there 60, or after what `Retry-After` says. After 10 tries it is dropped. |
| Anything else | The batch is dropped, because sending it again would not help. |

| Limit | |
|---|---|
| Waiting spans, and waiting logs | 2048 each |
| Attributes on a span, event, link or log record | 128 each |
| Events and links on a span | 128 each |
| Attribute combinations of one instrument | 2000. The rest is added up in one series with `otel.metric.overflow` |

What a span or log record lost to a limit is noted in its dropped counts.

## Shutdown

When Roblox closes a server, the library sends what is left. Spans that have not ended by then are lost.

If your game ends spans while it closes, do both yourself so that they happen in the right order:

```lua
local otel = Otel.start({
	serviceName = "my-game",
	endpoint = Otel.secret("otlp_endpoint"),
	shutdownOnClose = false,
})

game:BindToClose(function()
	for _, visit in visits do
		visit:finish()
	end
	otel:shutdown()
end)
```

Roblox gives all of this 30 seconds.

## Outside Roblox

`Otel.new(host)` makes a provider that uses what you give it. It has no timers: call `forceFlush` or `shutdown` to send.

| Field | |
|---|---|
| `resource` | Attributes |
| `now(): number` | Unix seconds |
| `encode(value): string` | To JSON |
| `send(body, signal)` | Posts the body for `"traces"`, `"logs"` or `"metrics"`. Returns the status (0 for no answer), and optionally the headers and the body |
| `decode(text): any` | Optional. From JSON, to read partial success |
| `wait(seconds)` | Optional. Lets `shutdown` try again |
| `warn(message)` | Optional |
| `sampleRatio`, `maxQueue`, `maxBatch` | Optional |

In Lune:

```lua
local datetime = require("@lune/datetime")
local net = require("@lune/net")
local serde = require("@lune/serde")

local otel = Otel.new({
	resource = { ["service.name"] = "my-tool" },
	now = function()
		return datetime.now().unixTimestampMillis / 1000
	end,
	encode = function(value)
		return serde.encode("json", value)
	end,
	send = function(body, signal)
		local ok, response = pcall(net.request, {
			url = "http://localhost:4318/v1/" .. signal,
			method = "POST",
			headers = { ["Content-Type"] = "application/json" },
			body = body,
		})
		return if ok then response.statusCode else 0
	end,
	warn = print,
})
```

This is also handy in tests of your own game: keep what `send` receives, and check it.
