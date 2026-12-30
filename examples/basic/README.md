# Example: coin game

A baseplate with one coin. Every visit is a trace, and every coin is a span in it.

| Signal | Name | |
|---|---|---|
| Span | `visit` | From joining to leaving |
| Span | `coin.collect` | A coin, inside the visit |
| Event | `visit.start` | |
| Counter | `game.coins` | By `game.coin.kind` |
| Observable gauge | `game.players` | |

## Run it

1. Start a collector on port 4318, as in [the main README](../../README.md#see-it-on-your-computer).
2. From the root of the repository, build and open the place:

   ```sh
   rojo build examples/basic -o example.rbxl
   ```

3. Press Play in Studio and walk into the yellow block. `coin.collect` shows up within five seconds, the metrics within ten.
4. Stop the game. The `visit` span is sent as the server closes.

The code is in [`Main.server.luau`](Main.server.luau).
