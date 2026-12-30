#!/bin/sh
# Type check (when luau-analyze is installed) and tests. Needs lune.
cd "$(dirname "$0")/.." || exit 1
LUNE=${LUNE:-lune}
ANALYZE=${ANALYZE:-luau-analyze}
if command -v "$ANALYZE" > /dev/null; then
	# The standalone checker does not know Roblox's own globals.
	file=$(mktemp -d)/init.luau
	{ echo '--!strict'; echo 'local game: any, warn: any, task: any, DateTime: any, Enum: any, Random: any, typeof: any = nil, nil, nil, nil, nil, nil, nil'; tail -n +3 src/init.luau; } > "$file"
	"$ANALYZE" "$file" || exit 1
	echo "types ok"
fi
"$LUNE" run tests/run && "$LUNE" run tests/docs
