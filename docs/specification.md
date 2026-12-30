# Specification compliance

What this library supports of the [OpenTelemetry specification](https://opentelemetry.io/docs/specs/otel/). The features follow the [compliance matrix](https://github.com/open-telemetry/opentelemetry-specification/blob/main/spec-compliance-matrix.md) of the official SDKs, shortened. This is our own assessment.

`+` supported, `-` not supported.

## Where Luau differs

| Specification | Here | Why |
|---|---|---|
| `End` a span | `span:finish()` | `end` is a reserved word in Luau |
| Start an active span | `tracer:withSpan(name, options?, fn)` | It also ends the span, so nobody can forget to |
| Enumerations | Text, such as `"client"` and `"error"` | Checked by the type checker, and needs no imports |
| Context as an object | The parent span, or its span context | There is no baggage to carry yet |
| Timestamps | Unix seconds, with a fraction | What Roblox's `DateTime` gives |
| Environment variables | Options of `Otel.start` | Roblox has none |

## Traces

| Feature | |
|---|---|
| Global provider, and several providers | + |
| Get a tracer with name, version, schema URL and attributes | + |
| Implicit parent from the active context | + |
| Active span follows into new coroutines | - |
| Span kinds, links and attributes at creation | + |
| Links after creation | + |
| User-defined start and end time | + |
| Update name, set status, record exception, `isRecording` | + |
| Span limits for attributes, events and links | + |
| Configurable span limits, attribute length limit | - |
| Parent-based sampler with a trace id ratio | + |
| Custom samplers, span processors and id generators | - |

## Context propagation

| Feature | |
|---|---|
| W3C `traceparent`, inject and extract | + |
| W3C `tracestate` | - |
| Baggage | - |

## Metrics

| Feature | |
|---|---|
| Counter, UpDownCounter, Histogram and Gauge | + |
| Observable Counter, UpDownCounter and Gauge | + |
| Unit, description and bucket boundaries as advice | + |
| Instrument name check, duplicates | + |
| Cumulative temporality | + |
| Delta temporality | - |
| Cardinality limit with overflow attribute | + |
| Explicit bucket histogram with min and max | + |
| Exponential histogram | - |
| Views | - |
| Exemplars | - |
| Remove a callback | - |

## Logs

| Feature | |
|---|---|
| Emit with all fields of the data model | + |
| Events, with an event name | + |
| Trace context from the active or a given span | + |
| `Enabled` | - |
| Custom log record processors | - |

## Resource

| Feature | |
|---|---|
| Set attributes, and merge with the detected ones | + |
| SDK, service instance and Roblox place attributes | + |
| Schema URL | - |

## Exporter

| Feature | |
|---|---|
| OTLP over HTTP with JSON | + |
| OTLP over HTTP with Protobuf, OTLP over gRPC | - |
| gzip | + |
| Custom headers | + |
| Retry of transient errors, with exponential backoff and jitter | + |
| `Retry-After` in seconds | + |
| `Retry-After` as a date | - |
| Partial success | + |
| `User-Agent` that names the exporter | - (Roblox sets this header itself) |
| Other exporters | - |

Something missing that you need? [Open an issue](https://github.com/kaspernissen/opentelemetry-luau/issues).
