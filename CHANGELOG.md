# Changelog

All notable changes to this project are written down here. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows [Semantic Versioning](https://semver.org/). See [VERSIONING.md](VERSIONING.md).

## [Unreleased]

### Added

- `Otel.start` for Roblox servers: secrets, a separate Studio endpoint, sending in the background and at server close
- Traces: spans with kinds, attributes, events, links, status and exceptions; `withSpan`; parent-based ratio sampling
- Metrics: counters, histograms and gauges, with observable variants and a cardinality limit
- Logs: records and events, connected to spans
- OTLP/HTTP exporter with JSON and gzip, retry with backoff, `Retry-After` and partial success
- W3C `traceparent` with `Otel.inject` and `Otel.extract`
- `Otel.new` for use outside Roblox
