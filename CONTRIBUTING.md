# Contributing to opentelemetry-luau

Thank you for helping. By contributing, you agree that your work is licensed under the [Apache License 2.0](LICENSE).

## Before you start

For a small fix, send a pull request. For a new feature or a change to the API, [open an issue](https://github.com/kaspernissen/opentelemetry-luau/issues) first, so that we agree on the approach before you spend time on it.

In a bug report, include the version (`Otel.VERSION`), whether it happens in Studio or in the published game, the `[otel]` lines from the output, and the smallest script that shows the problem. Leave out tokens and anything about players.

## Development

You need [Lune](https://github.com/lune-org/lune) to run the tests. [`luau-analyze`](https://github.com/luau-lang/luau/releases) adds the type check, and [Rojo](https://rojo.space/) builds the example.

```sh
scripts/check.sh
```

If the tools are not on your `PATH`, name them: `LUNE=/path/to/lune ANALYZE=/path/to/luau-analyze scripts/check.sh`.

| | |
|---|---|
| `src/init.luau` | The whole library |
| `tests/run.luau` | Tests of the library, with a clock and a receiver of their own |
| `tests/docs.luau` | Checks that the code in the documentation compiles |
| `examples/basic` | A small game |

The tests do not cover `Otel.start`, because it needs Roblox. If you change it, play the example in Studio with a collector running (see its [README](examples/basic/README.md)), and say in the pull request what you saw.

## Design choices

- **Follow the specification.** Use its names and rules. Where Luau or Roblox makes that impossible, choose what a Luau developer expects and add it to [docs/specification.md](docs/specification.md).
- **Never break the game.** After `start`, no function may throw. Bad input is ignored with one warning. Recording does not yield.
- **Never leak.** The library adds nothing about players, and never prints secrets.
- **One file, no dependencies.** Anyone can paste it into Studio.
- **Roblox stays in `Otel.start`.** The rest must run in Lune, or it cannot be tested.

## Pull requests

1. Fork the repository and make a branch.
2. Make the change, with a test that fails without it.
3. Run `scripts/check.sh`.
4. Update the documentation, and add a line under Unreleased in [CHANGELOG.md](CHANGELOG.md).
5. Open the pull request, and say what changes for someone who uses the library.

Code is in strict mode, indented with tabs. Comments explain why, not what.

## Releasing

1. Set the version in `src/init.luau` (`VERSION`) and `wally.toml`.
2. In [CHANGELOG.md](CHANGELOG.md), rename Unreleased to the version and date, and add a new empty Unreleased.
3. Run `scripts/check.sh`, and play the example in Studio.
4. Commit, tag the commit `v0.1.0`, push the tag, and make a GitHub release with the changelog entry.
