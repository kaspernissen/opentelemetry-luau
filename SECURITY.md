# Security policy

## Reporting a problem

Please do not open a public issue. Use [private vulnerability reporting](https://github.com/kaspernissen/opentelemetry-luau/security/advisories/new) on GitHub, and include the version and how to reproduce the problem.

## Supported versions

Only the latest version gets security fixes.

## For your game

- Keep the endpoint and the token in Roblox [secrets](https://create.roblox.com/docs/cloud-services/secrets), never in code. Roblox only sends a secret to the domain you set for it.
- Use a token that can only write telemetry.
- Keep the library on the server. A client must never have the token, and what a client tells the server can be made up, so check it before you use it as an attribute.
- Leave players' names, user ids and chat out of your telemetry.
