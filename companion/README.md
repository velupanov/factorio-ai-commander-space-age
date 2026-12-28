# Windows single-player companion

Play a normal Factorio 2.1 save on Windows x64. Keep the game unpaused for commands and replies. The only other Windows process is a small local relay. No dedicated game server, RCON password or second game instance is needed.

```text
Windows                                       Mac
Factorio + AI Bridge <-- localhost UDP --> FactoryBridge.exe
                                                 |
                        private network, mutual TLS 1.3
                                                 |
                                         commander.py
                                           /       \
                              local fai-mcp         OpenAI
                              math and layouts      plan or API key
```

**Already have the paired Windows archive?** Follow [Windows.txt](Windows.txt). The archive includes a client private key. Transfer it only to your own PC through a private channel. Never publish it or put it in a repository or shared mod folder. Keep the Mac awake. You can start and stop the gateway with the two Mac command files once setup is complete.

## Try it in game

1. Put the inner mod ZIP in `%APPDATA%\Factorio\mods`. Set the Factorio launch arguments to `--enable-lua-udp 27200` and start the extracted `FactoryBridge.exe` next to its `pair` directory.
2. Load a copy of your single-player save. Type `/fai-link` once per load and wait for confirmation. Use it again after restarting the relay.
3. In **Engineer**, type `follow me` and click **Approve** or type `approve`. Reopen the window with the top button or `/fai-chat`. Try `craft iron-gear-wheel 3` and hand over six iron plates with **Give missing** while standing nearby.
4. Try `/fai-ask Check my factory for bottlenecks. Compare assembler tiers at 1 green circuit per second under 250 kW. What should I change first?` You can also use `@ai` or `!ai` in chat. Ask a follow-up to revise the budget.
5. Use `/fai-cancel` to discard the current proposal or `/fai-unlink` to disconnect. Approved jobs persist independently. Save and load resets the link and approvals.

### Working together

**Dictate** listens for one English utterance through Windows desktop speech recognition and puts the result in the draft box. Review it and press Send. **Voice off** toggles local spoken replies. This optional feature uses fixed Windows PowerShell commands and System.Speech. It requires a microphone and installed desktop recognizer for dictation, and a local voice for playback. The relay removes voice controls before forwarding the poll response. No microphone recording or unconfirmed draft is sent to the Mac.

The window keeps up to 80 entries per player in the save. **Clear** removes this history, the draft, pending requests and approval, and resets the Mac conversation. Older save files and console history are separate. **Stop** interrupts active work and following. **Cancel** discards a pending order. Neither removes existing buildings.

Try “Improve my factory. Check power and materials first.” The agent inspects power and nearby machines, then can propose a specific job. Local alerts stay advisory. The first approval brings an empty-handed engineer to your surface if needed. Work uses normal-quality materials, researched recipes, a walking character and actual crafting time. The engineer resumes following when idle. On a shortage it checks again every five game seconds and accepts a handoff or one collection, crafting or line-building side order. The original job resumes afterwards.

### Capabilities

| Tool | Purpose |
| --- | --- |
| `power`, `assess_grid` | Compare generator capacity with full-load demand, boiler limits, solar storage, isolated networks and fuel samples. |
| `audit`, `production`, `inventory`, `engineers` | Check nearby recipes, theoretical flows, recent production, the player's backpack and engineer status. |
| `compare_production` | Solve up to three assembler tiers, rank by power or machine count, and report input rates and parallel belts. Repeat with a changed target or kW budget. |
| `size_power` | Compare day/night solar with accumulators against steam. Reserve defaults to 15%. |
| `plan_block` | Generate a material list, footprint, performance and connection points for steam or iron/copper smelting. |
| `supplies`, `propose_work` | Check the engineer and nearby chests, then request gathering, handcrafting, deliveries or assembler rows. |
| `propose_solar`, `propose_block`, `propose_engineer` | Ask the player to approve a physical build, robot blueprint or companion command. |

The four math tools also appear in the upstream Rust MCP catalog. The Mac invokes only these functions in an isolated working directory. The agent can try new inputs but has no arbitrary Lua, shell, file, demolition or instant-build tool. The single-player workflow covers the above actions. Other upstream multiplayer features remain on their original transport.

The engineering estimates target standard Nauvis recipes, normal quality and sunlight. Production comparisons assume iron and copper plates as inputs where applicable, no modules and stone furnaces. Compare machine demand with the whole grid separately. Actual rates depend on belts, inserters, research, terrain, fuel, fluids and other loads. Treat custom recipes and other surfaces as estimates. Local audits are centered on the current player, up to 128 tiles. The inventory check counts the backpack, excluding logistics storage.

### Commands that work without a model

| In-game command | Result |
| --- | --- |
| `/fai-ask help` | List shortcuts. |
| `/fai-ask power`, `/fai-ask audit` | Estimate headroom or flag repeated starvation and blocked output. |
| `/fai-ask ratio electronic-circuit 2` | Compare machine counts and energy for two circuits per second. |
| `/fai-ask size 900` | Size extra generation in kW with 15% reserve. |
| `/fai-ask spawn`, `/fai-ask follow`, `/fai-ask stop` | Join and follow between jobs, or stop immediately. |
| `craft iron-gear-wheel 3`, `give iron-plate 6` | Request three gears or immediately hand over plates when within reach. |
| `fetch iron-plate 10`, `belt iron-plate 5`, `collect iron-gear-wheel 3` | Gather from storage, belts or machine and line outputs. |
| `refuel coal 10`, `supply iron-plate 5` | Carry items to a nearby boiler or compatible assembler. |
| `line iron-gear-wheel 1` | Build up to six chest-fed rows of assembling machine 1. Supply the west inputs and connect power. |
| `/fai-ask solar 900 60 40` | Propose a solar field for 900 kW plus reserve at absolute X 60, Y 40. The link substation sits north of the anchor. |
| `/fai-ask block iron-plate 6 40 20` | Propose six stone furnaces at X 40, Y 20. Also supports copper-plate. Supply ore and coal. |
| `/fai-ask block steam 2 50 30` | Propose two boilers and four engines. Choose a north-facing shoreline for the pump and supply coal. |

The builder checks placement before asking, then repeats the check at approval. Only one proposal is active. Approve it once within two minutes of simulation with the button, `approve` or `/fai-approve`. The default is character construction. Prefix a building command with `bots` to request ghosts. A single construction network with robots must cover the whole layout. You still need materials and external connections. Friendly ordinary, storage and provider chests within 48 tiles of the order can supply regular jobs. Disable automatic supply or crafting in the game settings to restrict this. The solar tool requires panel, accumulator and substation research. All layouts are limited to 500 entities, within 512 tiles. Choose clear land away from player structures.

## Set up the Mac from source

Use Python 3.13, Go 1.23+, Rust 1.94, CMake and a working C++/Clang toolchain. Commands assume the repository root. The Windows relay uses only the Go standard library.

```sh
mkdir -p dist
python3.13 -m venv dist/venv
dist/venv/bin/python -m pip install -r companion/mac/requirements.txt
(cd rust && cargo build --locked --bin fai-mcp --bin fai)
(cd companion/relay && GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o ../../dist/FactoryBridge.exe .)
dist/venv/bin/python companion/mac/commander.py pair --bind "$(ipconfig getifaddr en0)"
dist/venv/bin/python companion/mac/commander.py login
dist/venv/bin/python companion/mac/commander.py serve
```

For a home network, the example uses the Mac's Wi-Fi address on en0. If your active adapter differs, substitute its private IPv4 address. A router DHCP reservation keeps the destination stable. For a Tailscale pairing, use `$(tailscale ip -4)` instead.

To switch networks without replacing certificates, stop Commander, set the Mac's `dist/private/pair/mac.txt` to the new private IPv4 address and TCP port in `IP:port` format, run `dist/venv/bin/python companion/mac/commander.py package`, and restart Commander. On Windows, replace just `pair\mac.txt` with the updated file, restart the relay and type `/fai-link`.

The default pairing address is loopback for local tests. The default listener port is TCP 28443. Do not expose it on a public interface. Allow the paired PC to reach it through the private network. The Mac never accepts inbound UDP.

The private package is `dist/private/Commander-Windows-PRIVATE.zip`. Only the Windows key, its certificate and the pairing CA certificate travel with the relay. The Mac server key stays on the Mac. The signing key is discarded. Pairing certificates expire after a year. To update the mod or relay, rebuild and run `commander.py package` using the same interpreter. To rotate or revoke the pairing, stop the service, move the entire private directory to secure storage, and run `pair` again. The old archive cannot connect to the new pairing.

### Account and privacy

- Use **Continue with ChatGPT** to authorize this personal agent in your browser. The agent uses [the official local-app sign-in flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) and the [Responses API](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference). It keeps one registration on this Mac, with private files under `~/Library/Application Support/Factorio Commander`. Tokens are stored with mode 0600. The CLI uses the first visible account model unless you pass `--model` to `serve`. Run `logout` to stop the gateway and revoke the session. Reauthorize the same registration after logout.
- The default `serve` uses that plan when authorized. Without it, local commands are available. `--backend local` forces offline mode. For explicit API billing, set `OPENAI_API_KEY` on the Mac or in the ignored repository-root `.env.local` and run `serve --backend api`. No automatic billing switch occurs.
- The Mac constructs new HTTPS requests. It sends the agent instructions, questions, player name, up to six recent chat exchanges, selected game facts and tool results. The remote service sees the Mac's network egress, including any VPN, and the authorized account. The relay's address, client headers, game and OS versions, mod list, certificates and link identifiers are excluded. Information typed into chat can still identify you. The Mac holds recent context in memory. The window history lives in your save and the game can record console messages.
- Local low-power and production tips run by default while linked. They have a five-minute cooldown per category. A local scan runs every five game minutes. To allow automatic model calls on new findings, explicitly start with `serve --proactive`. These calls consume plan usage or API funds and cannot trigger proposals. Each chat turn is bounded to seven model calls. The default gateway makes no background inference calls.
- Factorio exposes [localhost UDP](https://lua-api.factorio.com/latest/classes/LuaHelpers.html#recv_udp) to local processes. Use a trusted Windows PC. The adapter accepts only selected observations and approval requests. It rejects multiplayer. The single-player transport follows [Serf's UDP approach](https://github.com/stirby/factorio-serf) with its own FC1 request IDs, bounded pull-based reply fragments, and retry handling. The Windows and Mac halves must come from this fork.

### Optional API-key endpoint for other personal apps

Run `dist/venv/bin/python companion/mac/compat.py` separately. It requires the Mac API key. It listens only on `http://127.0.0.1:28444/v1`. Set the client key to the contents of the private `local-app-token` file in the application support directory. For another device use a private SSH port forward if you already have SSH access to the Mac. This endpoint supports model listing and text chat completions with optional streaming. The model is fixed on the Mac. Only roles and text are copied from messages. Images and function calls are rejected. This separate endpoint cannot use ChatGPT plan credentials.

## Verification

```sh
(cd rust && cargo test --locked --lib --test mcp --test agent --test companion && cargo clippy --locked --lib)
rust/target/debug/fai check-mod
find mod -name '*.lua' -exec luac -p {} \;
(cd companion/relay && go vet ./... && go test -race ./... && go build -trimpath -o ../../dist/relay-test .)
dist/venv/bin/python -m pip install ruff mypy
dist/venv/bin/ruff check companion/mac companion/tests
dist/venv/bin/mypy --check-untyped-defs companion/mac
dist/venv/bin/python -m unittest discover -s companion/mac -v
```

For the optional engine smoke test, unpack the Linux 2.1 headless distribution under `dist/factorio` and run `dist/venv/bin/python companion/tests/smoke_engine.py` with Docker. It creates a disposable world in a temporary directory, substitutes a player and UDP socket, and calls the real mod handlers and construction queue. A benchmark then exercises actual walking, transfers, crafting, construction, item production and robot coverage. Add `--base-only` to run without the expansions. GUI widgets and speech devices use test doubles. The regular client does not use this test world.

For a Windows playtest, verify that cancelling an order or letting one expire leaves the save unchanged. Approve a spawn and confirm the engineer is visible, then ask for a power diagnosis. Try a blocked site before a clear one. Pause and unpause, disconnect with `/fai-unlink`, reload and reconnect. If the relay stops responding, confirm the game was launched with the UDP flag, the console is closed and the simulation is running. Reissue `/fai-link` after changing saves or restarting the relay.
