# Versioning

This project follows [Semantic Versioning 2.0](https://semver.org/).

## Before 1.0

A minor version (0.1 to 0.2) may change or remove parts of the API. The [changelog](CHANGELOG.md) says what changed and how to adapt. A patch version (0.1.0 to 0.1.1) only fixes problems.

## From 1.0

Changes that break your code only come in a major version.

## What counts as the API

- The functions, methods and options in the [API reference](docs/api.md) and [configuration](docs/configuration.md)
- The exported types
- The names of the resource attributes the library sets

These may change in any version:

- Fields and functions that start with `_`
- The text of messages in the output
- Default limits and intervals, when noted in the changelog

The library is one file, so your game uses one version of it at a time. The API and the SDK are not versioned apart, unlike in the official SDKs.

## The specification

New versions follow the stable parts of the [OpenTelemetry specification](https://opentelemetry.io/docs/specs/otel/). `telemetry.sdk.version` in your telemetry says which version of the library sent it.
