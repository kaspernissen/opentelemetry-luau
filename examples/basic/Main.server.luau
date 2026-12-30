--!strict
-- Touch the yellow block to collect a coin. Every visit is a trace, every coin a span.
local Players = game:GetService("Players")
local Otel = require(script.Parent.OpenTelemetry)

Otel.start({
	serviceName = "coin-game",
	-- For the published game. Studio sends to http://localhost:4318 by itself.
	endpoint = Otel.secret("otlp_endpoint"),
	headers = { Authorization = Otel.secret("otlp_token", "Bearer ") },
	metricInterval = 10,
})
local tracer = Otel.getTracer("coin-game")
local logger = Otel.getLogger("coin-game")
local meter = Otel.getMeter("coin-game")

local coins = meter:createCounter("game.coins", { unit = "{coin}", description = "Coins collected" })
meter:createObservableGauge("game.players", { unit = "{player}" }, function(observe)
	observe(#Players:GetPlayers())
end)

local visits: { [Player]: Otel.Span } = {}

local function joined(player: Player)
	if visits[player] then
		return
	end
	-- No names or user ids: the telemetry does not need to know who it is.
	visits[player] = tracer:startSpan("visit", { root = true })
	logger:emit({ eventName = "visit.start", severityNumber = Otel.SeverityNumber.INFO, context = visits[player] })
end
Players.PlayerAdded:Connect(joined)
for _, player in Players:GetPlayers() do
	joined(player)
end
Players.PlayerRemoving:Connect(function(player)
	local visit = visits[player]
	if visit then
		visits[player] = nil
		visit:finish()
	end
end)

local coin = workspace:WaitForChild("Coin") :: Part
local resting = false
coin.Touched:Connect(function(hit)
	local player = Players:GetPlayerFromCharacter(hit.Parent)
	if not player or resting then
		return
	end
	resting = true
	tracer:withSpan("coin.collect", { parent = visits[player] }, function(span)
		span:setAttribute("game.coin.value", 1)
		coins:add(1, { ["game.coin.kind"] = "gold" })
		coin.Transparency = 0.8
	end)
	task.wait(2)
	coin.Transparency = 0
	resting = false
end)
