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
3. In **Engineer**, type `follow me`. The engineer starts immediately. Reopen the window with the top button or `/fai-chat`. Try `craft iron-gear-wheel 3` and watch the engineer look for supplies before offering a handoff.
4. Try `/fai-ask Check my factory for bottlenecks. Compare assembler tiers at 1 green circuit per second under 250 kW. What should I change first?` You can also use `@ai` or `!ai` in chat. Ask a follow-up to revise the budget.
5. Use `/fai-cancel` to discard the current proposal or `/fai-unlink` to disconnect. Started and queued jobs persist independently. Loading resets the network link and unconfirmed approvals.

### Following a job

Engineer opens under the upper-left toolbar. Drag the title to reposition the window. Closing the window keeps the order running. Reopen it with the top button or `/fai-chat`. The task panel preserves the active step independently of chat history. It shows elapsed game time, current operation, next steps, shortages and progress within the current step. Hover over the detail line for long lists. The engineer checks available supplies every five game seconds and tests real output once per game second. The panel counts physical robot placements separately from pending ghosts.

### Reply status and speed

The response line shows a local command, context loading, compaction, a model request, reasoning when signaled, generation and tool activity. The counter shows the model call within the current reply. The time is elapsed simulation time. While the reply is pending, **Hide** and **Details** toggle a temporary panel. It shows the latest six tools with up to 120 characters each of input and output. In ChatGPT mode, a public reasoning summary appears when the provider supplies one, up to 600 characters. Private reasoning is excluded. The panel clears on steering or reply and stays out of chat history.

Click **Normal** or **Fast**, type `tier fast` or `tier normal` in Engineer, or use `/fai-tier [fast|normal]` in the console. Omitting the argument toggles speed. Normal is the per-player default in each save. The change takes effect on the next request, including its tool loop. Fast requests priority on the same model with the same reasoning effort. It may use more plan allowance or cost more in explicit API mode. **Fast requested** means unconfirmed. **Fast** on the response line means the provider confirmed priority. **Normal fallback** means priority was unavailable, rejected or downgraded. The gateway never moves from the subscription to paid API calls on its own.

### Steering a reply

Send another chat message while a model request is in progress to refine it. For example, follow “Поставь турели” with “Только на северной стене, сначала покажи план”. **Updating request** signals that the game accepted the update. The Mac checks for corrections between stages and every 400 ms even when inference is silent. It interrupts the old request and regenerates with the original question, ordered corrections and completed tool results. Each attempt may consume allowance. The saved conversation records a single combined exchange.

The game checks the turn and revision before executing commands and accepting replies, including fragmented messages. Corrections cannot approve an order. Jobs already accepted by the game continue. Use **Tasks** to inspect them, **Stop** to halt them and **Cancel** for a pending review. Local controls stay immediate.

### Goals and steps

Try “Цель — переделать северную оборону. Подготовь производство, поставь стены и пять лазерных турелей, подведи питание и проверь результат. Начинай”. A linked model can save one goal per player with up to 24 ordered steps. The objective, finished steps with evidence, unfinished plan, quantity corrections and current work reports are part of the save. They survive **Clear**, automatic compaction and reloading. Each new turn receives that state. The goal header shows the current step. Hover for the entire plan, or type `goal` or `цель`.

The engineer can group jobs in a step and run independent orders alongside it. When its own queue, placements and production checks finish, the game asks the model to inspect results and advance, issue missing work or explain a blocker. The model judges the evidence. Reaching the end of the queue alone cannot mark a step complete. Each check uses the selected model tier. Four automatic checks without a verified advance pause the goal. The game must be unpaused and linked on the same surface to continue. Relink after loading with `/fai-link`. Pending changes to existing equipment or removal always require fresh local approval. A declined or expired proposal pauses the goal.

- `pause goal` or `пауза цели` suspends further steps. Accepted jobs can finish. `stop` also stops current and queued work.
- `resume goal` or `продолжи цель` resumes from the current step. Ask in chat to revise the remaining plan. Verified steps stay in the save.
- `clear goal` or `сбросить цель` forgets the objective and its plan. Accepted orders and chat remain.

### Revising running work

Type `tasks` or `задачи` to see editable job IDs. Use `хватит 5` for one clear target, `хватит 5 турелей` or `limit #7 5 laser-turret` for a particular task. The number is the new **total**. With two placed, three more remain. The engineer recalculates pending materials and leaves finished buildings in place. You can change quantities for direct designs and shared ghosts within their original positions and for crafting, pickup and delivery requests. Released ghosts remain available to robots. Processing batches can finish and leave surplus. The model can also look up and revise a job in your language. Old versions of the order cannot overwrite a newer edit.

### Following the engineer on the map

Open the map with **M** and look for **Engineer** with the repair pack icon. A single tag follows the companion on charted ground every 15 ticks, including on train trips. Editing the tag keeps your version and creates a fresh locator. The locator is separate from numbered map pins and survives “unpin all”. It disappears while the engineer is off the chart or absent.

**Cyan arrows** trace the remaining walking path around obstacles. **Orange arrows** follow a live train path to the planned stop. The **gold dot** shows what the engineer intends to do there. A supply run can show “Pick up 12 × speed module 2” at a chest and then “Give you 12 × speed module 2” at your position. A temporary stop can identify a detour, a rock to mine or the station where the engineer will board or exit.

The route updates locally with the locator. It uses only live waypoints or rails and leaves gaps in unexplored areas. During replanning you may see just the destination. The line can end within reach of a worksite. Arrival, cancellation or a change of task removes obsolete drawings. The overlay never adds permanent pins or makes model requests.

### Getting unstuck

The engineer retries a blocked route at half-tile resolution and searches the surrounding walkable ground for exits. When there is no clear exit, he can mine a blocking wild tree, Nauvis boulder or volcanic rock within reach. This uses mining time and backpack space. He checks the obstacle and protected areas again just before mining and replans after each removal. Buildings, crops, cliffs and ruins are excluded. Stop cancels a dig. Clearing a building site still requires review.

Ask “Обойди с юга и продолжай задание” during a walk. The agent can inspect the destination and choose a temporary path with `route_status` and `route_via`. The game rejects stale choices. If normal pathfinding stalls and several local exits are available, the linked agent can also pick one automatically. The local search continues if the Mac is busy or offline. A sealed enclosure can still require player intervention.

### Map markers

Ask “Отметь на карте, где ты нашёл нефть” or “Сними метку у восточной стены”. The engineer can use `map_pin` alongside a work order. Each pin gets an **Engineer #ID** label. Only charted positions on the current surface are eligible. Manual markers survive reloads. Changing the label, icon or position of a marker makes it yours. Editing other people's markers is unsupported. Only the engineer's own unchanged labels and positions can appear in the model's pin list.

| Local chat command | Result |
| --- | --- |
| `pin 120 -35 Oil` or `метка 120 -35 Нефть` | Mark X 120, Y −35. Plain labels can use up to 96 UTF-8 bytes. |
| `pins` or `метки` | List up to 32 markers. Use the returned offset for the next page. |
| `unpin 3` or `сними метку 3` | Remove your engineer's marker #3. |
| `unpin all` or `сними метки` | Clear the engineer's markers on this surface. |

### Working together

Chat in any language supported by the model. The engineer responds in the language of your latest message. For example, try “Построй линию электронных схем. Подведи ленты и питание.” When a review appears, use **Approve** or type `одобряю`. Russian shortcuts include `следуй за мной`, `отмена`, `стоп` and `очистить`. Buttons, local status messages, offline commands and prototype IDs remain in English unless a shortcut is listed.

**Dictate** listens for one utterance through Windows desktop speech recognition and puts the result in the draft box. Review it and press Send. **Voice off** toggles local spoken replies. This optional feature uses fixed Windows PowerShell commands and System.Speech. It requires a microphone and installed desktop recognizer for dictation, and a local voice for playback. Dictation prefers a recognizer matching the Windows region. Cyrillic replies use a Russian desktop voice when installed. The relay removes voice controls before forwarding the poll response. No microphone recording or unconfirmed draft is sent to the Mac.

Use **+** for a multiline draft and **Send** to submit it. **Older** and **Newer** page through messages and long answers. Dictation and optional voice playback remain limited to short messages. Longer replies stay in the window.

The game saves each player's chat, completed exchanges, order updates and a rolling summary. Reopening the window, restarting the relay or using `/fai-link` restores the conversation on the next question. A 0.4 save can import pairs still present in its chat window. Messages already discarded by an earlier release cannot be recovered. **Clear** erases the transcript, summary, draft, pending messages and approval, then resets the Mac session. Older save files and console history are separate. **Stop** interrupts active work and following and clears queued orders. Existing ghosts remain for any construction robots. **Cancel** discards a pending order. Neither removes existing buildings.

Try “Improve my factory. Check power and materials first.” The agent inspects power and nearby machines, then can propose a specific job. Local alerts stay advisory. The first job brings an empty-handed engineer to your surface if needed. Work uses normal-quality materials, researched recipes, a walking character and actual crafting time. The engineer resumes following when idle. On a shortage it checks again every five game seconds, accepts handoffs and can switch to other work until supplies arrive.

### Orders, supplies and travel

Removing objects from a construction site, including trees or rocks, and changing existing equipment require local review. Walking through the wilderness uses the separate escape rules above. A repair that adds a connection to an existing machine or changes the recipe in an existing parts assembler counts as a change. Gathering goods, stocking or refueling machines, following, making parts, building on clear sites and helping with ordinary ghosts start directly. The game checks the prepared operations and rechecks sites before placement. A new obstacle can stop a job. A local approval covers only the displayed order.

Send more messages while work runs. Type `tasks` or `задачи` for the saved work list. The model can submit up to 32 separate jobs in one request. A single engineer handles physical work. Machines and robots can continue while he fetches materials, and production checks can continue in the background. Only one order requiring review can be pending at once. If a batch contains another such order, request it again after dealing with the first.

On the first playable ticks after loading, the mod indexes chests, machines, recipes, belts and eligible character corpses. It refreshes snapshots in batches. The model receives totals, example positions, open tasks and summaries of explored factories when you chat. It can request live inventory pages by item and surface. The engineer rechecks the actual inventory at pickup. Normal items can come from ordinary chests, storage and provider chests, machine outputs, transport belts and accessible character corpses. Requester and buffer chests and no-AI areas are excluded from collection. A production line still needs nearby continuous inputs, a power source and a physical route.

There is no maximum pickup distance or walking deadline on the current surface. No cross-planet transport is provided. If a useful direct scheduled train is available, the engineer walks to the station, boards a free seat on a stationary automatic train and exits at a stop. A missed train leads to a walk. Ambiguous station names, passenger conditions, occupied seats and blocked paths can prevent a ride. Passenger rides leave timetables, manual mode and freight alone. A stop request mid-ride takes effect at rest. The engineer is immune to normal damage. Player health and other entities are unaffected.

Type `recover` or `забери вещи` to bring back stacks from the nearest eligible character corpse. Use `recover 301 411` for a body within three tiles of a point. Only your own or unclaimed bodies are eligible. Original stacks keep their quality and settings. Free slots in both backpacks help with transfer. Stopping leaves carried stacks in his inventory. Use `recover` again to resume the handoff before sending him on other work.

### Craft orders, deliveries and beacons

- `craft repair-pack 100` or `Скрафти мне 100 ремкомплектов` requests 100 additional packs. Each order takes 1–500 items. If the recipe is locked, research it while the order waits. With only enough parts for 17, the engineer starts those 17 and keeps 83 on the work list. The game rechecks the ingredients as work finishes. Stock already in the backpack does not count toward the new order.
- Consecutive craft requests on the same surface share a materials plan for up to 32 requests. The engineer counts common components once, includes extra output from multi-item recipes and finishes paid batches before recalculating. Other jobs keep their place. Use `tasks` to see how many units remain for each request.
- `come` or `Иди ко мне` takes priority over the current walk. The engineer follows your moving character for this trip while a handcraft continues. The suspended job then resumes.
- `hand repair-pack 100` walks over with up to 100 packs from the engineer's own backpack. `bring speed-module-2 12` asks him to gather 12 normal-quality modules, including stock in ordinary wooden chests, or make up the shortage if possible. Free inventory space if a delivery pauses.
- `beacon speed-module-2 12` distributes **12 modules total** across compatible free slots, starting with the closest beacons. Add X and Y to choose a single beacon. The engineer shows the targets for local approval. He leaves occupied slots alone and rechecks the reviewed inventories before loading.

For eligible components the game estimates travel via the pickup site, production time and workshop setup. It compares available stock, active lines, a powered assembler already set to the recipe, handcrafting and a portable workshop. The estimate uses running speed, reach and straight-line distances. Detours and waiting can change the outcome. It recalculates as inventory changes. A known shortage blocking even the smallest feasible batch can defer a long trip until work can proceed. Explicit pickup commands still mean pickup and `craft` requests additional output.

The engineer can craft, place, feed and pack one to three temporary assemblers on clear powered ground, including a single machine for supported assembly-only recipes such as engine units. He considers speed modules when available or worth making. `workshop` explicitly prepares the full three-machine kit and compatible modules. Missing power, ingredients, research or room can prevent setup. Changed or obstructed equipment may remain on site.

### Tracks, freight and defense

| Command | What it does |
| --- | --- |
| `defense` or `У меня проблема с плеваками, что делать?` | Check nearby defenses and visible threats and suggest a side. This command only gives advice. |
| `defense blueprint north` | Put a reusable wall and turret blueprint on an empty cursor. |
| `defense mark north` | Mark the segment with 18 ghosts. An empty cursor can also receive the blueprint. Construction robots may begin immediately. |
| `fortify` or `Укрепи мою базу` | Build one segment of 16 walls and two gun turrets. Load ten magazines into each. Repeat on another side or add a direction and center, for example `fortify west 300 104`. |
| `rail 101 201 201 201` | Lay a dedicated two-way ground track with a stop at each end and paired signals. |
| `freight iron-ore` | Find a surveyed ore patch and a powered connection near the player. Build a mine, power connection, track, stations and shuttle. Check for ore in the receiving chests. |
| `freight iron-ore 433 195 300 104` | Search around X 433 Y 195 for ore and around X 300 Y 104 for base power. The last two coordinates are optional. Copper ore, coal and stone also work as `copper-ore`, `coal` and `stone`. |
| `schedule X Y LOAD_X LOAD_Y UNLOAD_X UNLOAD_Y` | Select a stationary manual train by locomotive position and two uniquely named stops connected to rail. After approval, replace its timetable with full-load and empty-unload conditions and switch it to automatic. No passengers, schedule groups or interrupts are supported. |

Freight uses two drills, two opposed locomotives, one wagon and two output chests. The train leaves the mine with at least 20 units of the requested ore and waits for an empty wagon at the base. Each locomotive starts with 50 coal. Keep the output chests draining and refuel as needed. For automatic siting, stand within 48 tiles of a powered pole. The search samples charted ore areas up to 3,000 tiles away. Give coordinates for an overlooked patch.

The track planner tries dedicated straight and bent routes on surveyed ground. Allow at least 60 tiles for a straight line or 42 tiles on each axis for a right angle, with a combined limit of 4,096 tiles. Choose different endpoints if water, cliffs, existing tracks, buildings or protected areas block the route. There is no junction or bridge planner. Removing identified trees or rocks and changing an existing train schedule require local approval. Check fuel and connectivity when scheduling an existing train.

### Robot networks

The local Rust planner links roboports, finds clear spaces and routes electric poles around surveyed obstacles. The engineer collects or makes the parts, walks to each site and checks the resulting network in game. The map survey stays on the paired computers. The model receives selected statistics and plan summaries.

| In-game command | Result |
| --- | --- |
| `robots status` | Read live robot counts, availability, repair pack stock and charging queues. |
| `robots cover` | Link production and defense sites on the current surface. Add `X Y radius` to cover a square. |
| `robots extend iron-ore` or `robots extend 420 150` | Reach an uncovered charted patch or a point from an active network. |
| `robots optimize` | Fill coverage gaps, restore power to inactive ports and add capacity near queued robots. |
| `robots fleet 25 50` | Maintain totals of 25 construction and 50 logistics robots. Repeat to change limits on the same line. |
| `robots load 5 10` | Insert 5 more construction and 10 more logistics robots at an existing live port. |
| `robots request iron-plate 50 120 80` | Set a normal-quality request at (120, 80). Keep unrelated filters. |
| `robots defend` | Supply reachable gun turrets and stock repair packs in the network. |

The network needs power and unlocked technology. For spans over 600 tiles the planner follows occupied sites across the map. A survey covers up to 4.5 million tiles and 65,536 targets. For a very dense base or a route over 1,000 placements, use smaller jobs with a radius up to 300. For ore, the search checks charted patches within 2,000 tiles. Queue measurements are sampled every five game seconds. A small queue must persist across samples to justify expansion. Up to three extra ports can be planned at a congested port. If no safe powered route is available, choose a nearer endpoint.

A new robot factory reads fleet totals from its own roboport and limits the two output inserters through the circuit network. With requester chests, a third assembler produces flying robot frames. Supply steel, batteries, electric engine units, electronic circuits and advanced circuits through the same logistics network. Before requester research the engineer brings ready frames and circuits to ordinary input chests between jobs while linked, with auto-supply on. Stop cancels those deliveries. Repeat the fleet request to resume them. The periodic audit flags persistent charging queues without starting a job. The perimeter job seeds a provider chest and feeds up to 64 accessible gun turrets per run. Ongoing ammunition and repair pack supply depends on network stock. The native inserters, requests and robots keep working without the relay.

New construction starts immediately. Review changes to existing equipment, turret feeds, robot limits, loading, power restoration and network mergers in game. The engineer rechecks the affected objects before editing them. Shared requester sections are preserved. For a read-only estimate ask for a plan and materials first.

### Turret supply

The engineer checks new laser turrets and flamethrowers after direct construction or a shared blueprint job, including ghosts finished by robots. A ghost-only request just marks the design. Ask for placement only to skip connections. For existing turrets use `turrets check` or `turrets connect`. Both commands take an optional X Y center and default to 48 tiles around the player. In chat the model can use `turret_scan` and `propose_turrets` with a radius up to 256, an entity name or a specific unit ID. The first is read-only. The second queues additive work.

The engineer searches charted ground on the same surface. It extends an operating power network with small or medium poles and routes pipes from accessible outlets of crude oil, light oil or heavy oil. It can use underground pairs to cross obstacles and fill an empty branch that serves only flamethrowers. It checks clearance, protected zones, other networks, fluid conflicts and pipeline extent, and uses the ordinary collection and construction queue. Source and turret markers expire after five minutes of game time. New connections consume supplies from the source network.

Route searches have a finite budget. No new extraction wells, pump chains, grid mergers or changes to existing equipment settings are made. A changed route can leave partial work in place. The final count requires a powered network with stored laser energy, or compatible fuel in the line and in the flamethrower's own buffer. That verifies supply at check time. It does not measure continuous firing capacity.

### Direct construction and custom designs

Ask in chat for a single building, a new layout, or a repeated cell. Try “Place one laser turret and one flamethrower turret side by side near me. Use real parts without ghosts.” This works with an empty cursor. The engineer can look up the installed game's placeable buildings, their footprints, research, wire reach and placement items. It checks clear, charted ground and protected areas, visits each site, consumes actual items and connects new devices. If a new obstruction appears, the engineer skips the occupied spot. Laser and flamethrower supply runs automatically. Specify any other connections you need.

| In-game command | Result |
| --- | --- |
| `place laser-turret` | Find a clear site and build directly, even with the model offline. |
| `place flamethrower-turret 120 30.5 0` | Set the center and direction explicitly. Use 0 north, 4 east, 8 south or 12 west. |
| `blueprint direct draft 2` | Build a new custom design in person without stamping ghosts. |
| `blueprint save draft 2` | Copy a reusable design to an empty cursor. |

Omit the draft number to use the latest one. A custom design can start with an empty cursor. A draft can be saved even if the automatic search finds no site. Choose a free site in a new preview before using that draft for construction. Direct construction is for new layouts with ordinary placement items. Imported blueprints can contain modules, train schedules, tags and other settings. Use native placement for those.

### Recipes and ghosts

Ask for a recipe by product, set a specific ghost recipe, place new ghosts from a custom design or build directly. The catalog reads compatible installed categories, products, ingredients and fluids. A recipe can be planned on an eligible ghost before research. The engineer checks the recipe after the change. To change a live machine, select an idle, empty, researched target with no circuit control or modules. He walks to the reviewed machine and rechecks its identity and contents before editing. Automatic and fixed recipes, special terrain, fluid connections, protected areas and vehicle equipment still matter.

### Signal circuits

Try “Design a constant X=8, multiply X by three into Y and turn on a lamp when Y exceeds ten. Connect the devices with red wires and save a reusable blueprint to my cursor.” For a live edit, try “Inspect the arithmetic combinator near 120 30 and change its multiplier to five. Keep its wires.” Review the device numbers and changes, then use the local approval button. The engineer visits the devices and checks their identities, connections and settings again. If those change before work, request a fresh plan.

The planner can route red and green wires, including distinct inputs, outputs and feedback loops. It can configure constants, arithmetic, multi-condition deciders, selectors and compatible circuit-controlled devices. Managed constant sections stay protected. Live inspections page through 24 devices and 16 measured signals per port, within 64 tiles of the specified point. Review up to 32 live setting changes and 64 wire changes together. Changes to live wiring require local approval. A blueprint revision alone leaves the factory untouched.

### Revising blueprints

Select a blueprint, then ask the engineer to compare alternatives before placement. For example, ask “Keep the same inputs and outputs. Replace yellow belts with red, check the inserters and show how the bill changes.” Then ask to mark or build a specific variant. A design discussion leaves the world unchanged.

| In-game command | Result |
| --- | --- |
| `blueprint inspect` | List the selected blueprint's parts. |
| `blueprint fit` | Look for a free site and orientation. |
| `blueprint upgrade` or `blueprint economy` | Preview a higher or lower researched tier where compatible. |
| `blueprint mark draft 2` | Place ghosts from draft 2. |
| `blueprint build draft` | Place the latest draft and start building together. |

Inspection pages contain up to 64 entities and 96 wires. The planner can revise a draft, shift individual parts by up to 32 tiles per axis, rotate them, change compatible recipes and add or omit components. Moving a wired device checks wire reach. Disconnect its wires before omitting it. Absolute grid snapping is unsupported for edits. Standard belts and short inserters include endpoint hints. Verify flow after building.

The game keeps the six most recent drafts for up to ten game minutes. Relinking, clearing chat or reloading discards them. When editing an existing blueprint, keep the same original selected until placement. The game checks the source, surface and site again at placement. It never writes the changes back to the source blueprint.

### Shared blueprints

Type `ghosts` or `покажи призраков` for a fresh count across the current surface, including old and untracked placements. The model can page through coordinates with `ghost_search`. Use `blueprint help all` or `дострой все призраки` to adopt eligible building ghosts, including those placed before the first link. Repeating the command skips tracked work.

Automatic help starts after the first link and is saved. The engineer tracks new building ghosts you place individually or by pasting a blueprint. Place a blueprint while another job runs to queue it. He collects components, uses ready or in-progress output, can supply an idle powered assembler that already has the matching recipe, and can handcraft a small part when that saves time. He pays the normal item cost at each ghost. A player or construction robot can finish other placements. Cancelled or already built ghosts are skipped.

| Chat command | Result |
| --- | --- |
| `blueprint mark 140 30` | Stamp a held blueprint for you. Construction robots may begin independently. |
| `blueprint build` | Find a clear nearby spot, place the held blueprint and start helping. |
| `blueprint build 140 30 slot 4` | Use a blueprint or active book page in backpack slot 4. |
| `blueprint help` | Help with existing eligible ghosts within 48 tiles. Add X and Y to choose a different center. |
| `blueprint off` or `blueprint on` | Disable or enable automatic help with future placements. |

A stamp uses a configured cursor blueprint, active book page or listed backpack slot. Choose a clear, charted anchor on the current surface. The engineer walks to distant construction sites. Large plans queue in batches of 256. A single expanded request can carry up to 10 MB through the relay. Stamp commands never force replacement. The engineer can assist with tile and building ghosts, including placement items of the required quality. Keep equipment-bearing vehicles for manual placement if a ghost cannot preserve their settings. Robots or the player handle remaining item requests. Inspection can share prototype names, local numbers, recipes, relative positions, directions, endpoint hints, slot numbers, material counts, wire connections, recognized circuit settings and measured signal values with the model. Blueprint strings, labels and tags stay in the game.

### Map and statistics

Ask “Where are all my gears being made? Check the whole planet and compare ten-minute production with consumption.” Then try “Which of those machines are waiting for ingredients?” A Russian example is “Найди все сборочные автоматы без электричества на Наувисе и дай координаты. Сравни выработку и потребление за час.”

The engineer can inspect explored surfaces and search all your force's placed buildings across a surface, including those far outside walking range. Filters include prototype, type, status, recipe and position. Search totals cover all matches. Detail pages hold 80 entries each. Inspection runs on demand, so a broad search on a very large factory can pause the simulation briefly. For a precise inventory, give a location or a prototype. The map lists explored chunks and reports terrain, natural resources and enemies only where currently visible. It cannot reveal unexplored terrain. Custom surface names are replaced by a numeric index and `custom` in the model input.

Graphs provide surface totals and rates for items, fluids, buildings and kills, plus average power flow by electric network. Choose a window from five seconds to 1,000 hours. The engineer can compare distant sites and travel to an approved repair. The `audit` shortcut checks your immediate area.

### Distant repairs

Type `optimize distant` or `Оптимизируй вдали` to find a stalled machine more than 48 tiles away. To choose a machine yourself, use its coordinates, for example `optimize 777.5 130.5`. Chat can also follow a discussion of a particular machine, such as “Can you fix the gear assembler at our western outpost? Tell me what you need first.”

- **Advice only** — A single machine preview can be brought up for review with `do it`. The game checks the target again. If several machines were discussed, specify the exact one. A conversational recommendation without a preview goes back to the planner for a concrete order.
- **Order awaiting approval** — Read the location, job and materials. Click **Approve** or type `approve` or `одобряю`. For an optimization or redesign order, `do it`, `go ahead`, `сделай это` and `выполняй` also count as approval. A question, a model reply or a tool call cannot approve anything. Approval expires in two game minutes. **Cancel** discards the preview.
- **On the road** — The engineer uses stock at the destination first and collects missing construction parts from eligible sources anywhere on this surface. The order can include manufacturing at the destination. Before departure, a shortage pauses the trip for a handoff or restocking. The panel shows travel distance. The engineer walks, checks the target and supplies on arrival, executes the approved repair, tests production for a repaired line and resumes following you. **Stop** interrupts the trip or work. Already collected items remain in the engineer's backpack.

Keep the player and engineer on the same surface. You can move around or stay at home. Trips require a walkable route. Remote targets are existing friendly assemblers and furnaces with supported solid recipes, or unfueled boilers. A targeted repair cannot switch to another machine or a new build when the target disappears. Continuous supply feeds, grid reach and robot coverage are checked at the destination. Protected areas remain excluded. New standalone production lines still use the local building rules.

### Redesigning a working line

Save a copy first. Ask “How could you rebuild my green circuit line using the machines I have?” to get advice. To request a specific proposal use `redesign`, `redesign electronic-circuit`, `redesign distant` or `redesign 138.5 130.5`. You can also ask in chat, for example “Перестрой линию шестерёнок. Покажи, что разберёшь и какие детали нужно принести.” The automatic search considers up to 64 matching machines, nearest first, on your current surface. Use coordinates from the map tool for a specific machine.

| Request | What the engineer can change |
| --- | --- |
| `redesign balance` | Swap the tiers of two assemblers connected by direct insertion when the recipe ratios predict more final product. Both machines are reused. |
| `redesign expand` | Put a faster assembler in the original position and move the recovered one into a free, powered bay with new inserters along the same input and output belts. |
| `redesign upgrade` | Replace up to three aligned assemblers or stone furnaces sharing a belt. A recovered tier can pay for another upgrade. |
| `redesign row 138.5 130.5` | Upgrade 2 to 12 compatible machines on a continuous straight belt in sections of up to three. Review the entire row once. The engineer verifies each section before proceeding. |

The game marks removals in red and replacements in green. Check the positions, estimated capacity, recovered parts, shortages and outage before approving. The engineer walks to the site, collects the net parts first and checks the exact machines, recipes and connections again before removal. A shortage pauses the job. Use **Give missing** or stock an eligible supply chest. The engineer mines and rebuilds from real inventory. Extra machines and items that cannot be reinserted stay in the backpack. Work in progress and partly burned fuel may be lost. If placement fails, the engineer attempts to restore that section immediately and reports incomplete recovery. **Stop** leaves completed changes in place.

Before dismantling, the engineer skips a section running below 60% of estimated recipe capacity. To build spare capacity deliberately, use `redesign capacity upgrade` or `redesign capacity row`. Each rebuild gets a five-second warmup and a comparison of equal 20–120 second output samples. Verification also requires a fresh batch from every rebuilt machine within five game minutes. A row stops on missing production or no measured gain. Capacity mode permits low utilization and no gain, but still requires fresh production. A sample measures the affected machines, and downstream congestion or starvation can limit sustained output.

This workflow handles regular, undamaged, normal-quality machines on solid recipes with inserters and existing connections. It skips machines with modules, connected circuits, protected locations or pending upgrades. It preserves the belt network and excludes fluid lines, train layouts and arbitrary area demolition. Ordinary `optimize` orders continue to repair existing machines without authorizing removal.

### Autonomous projects

Type `optimize` or “Оптимизируй производство”. These work requests go straight to the game planner. Questions about possible improvements remain conversational. The engineer starts routine jobs immediately and previews changes to existing equipment. Use `optimize electronic-circuit` to repair or expand that specific product. Use `bots optimize` to require construction robots.

The default planner starts within 48 tiles of you, compares local theoretical inputs and outputs, and checks for missing ingredients, missing output inserters, dry boilers and disconnected equipment. It tries up to four ranked repairs. If there is no suitable local job, it can look farther away. The distant search checks up to 32 ranked candidates in batches of four. It stops at the first batch with a feasible plan and favors fully stocked repairs within that batch. The map tool can page through the full list and target any individual machine. An outpost with ore, coal and electricity but no production machines can receive a first smelter. The ground preview shows feeds in blue, wire spans in yellow, machines in green and output in orange. It disappears on approval, cancellation, unlink or expiry. Each supply connection draws continuously. The preview places no ghosts and moves no items.

For an optimization build, a stocked construction network covering the whole site can do the work. Otherwise the engineer walks to eligible chests, machine outputs and belts for real parts. Connected lines and repairs compare stocking parts, crafting them by hand, using a configured assembler and setting up a powered parts machine. The dedicated workshop option includes the price of an extra assembler and the setup trip. The engineer walks to it, loads ingredients, waits for each batch, takes the results and continues the work. The machine stays on the map and the engineer can reuse it while it is idle and unconnected to other processes. A shortage pauses the project for resupply. Disabled auto-supply and auto-crafting also restrict gathering and manufacturing. An explicit crafting order can use an available configured assembler when that saves time.

Repairs preserve the existing machine and recipe. The engineer checks for new production after construction. A successful verification does not guarantee a sustained rate. Existing approved buildings, contents and robot orders can remain after a stop. If there is no safe project, the engineer reports a blocker or asks for a product. This single-player builder covers local solid-item production and construction robots. It cannot run arbitrary player actions, reconfigure trains, build an entire mine or manage fluid networks.

### Capabilities

| Tool | Purpose |
| --- | --- |
| `repair_sites` | Page through supported faults on distant machines on the current surface. |
| `world`, `map_chunks`, `map_area` | Browse explored surfaces and chunks, locate visible resource patches and inspect a 5 × 5 chunk area at any coordinates. |
| `map_search` | Count buildings by name, recipe and status, then inspect pages of positions, inventories, belt contents and network IDs. |
| `statistics` | Read per-surface production, consumption, power, construction and combat statistics over a selected time window. |
| `power`, `assess_grid` | Compare generator capacity with full-load demand, boiler limits, solar storage, isolated networks and fuel samples. |
| `audit`, `production`, `inventory`, `engineers` | Check nearby recipes, theoretical flows, recent production, the player's backpack and engineer status. |
| `compare_production` | Solve up to three assembler tiers, rank by power or machine count, and report input rates and parallel belts. Repeat with a changed target or kW budget. |
| `size_power` | Compare day/night solar with accumulators against steam. Reserve defaults to 15%. |
| `plan_block` | Generate a material list, footprint, performance and connection points for steam or iron/copper smelting. |
| `factory_floor` | Inspect repair candidates, belts, outputs, chests and local robot networks for up to 12 items. |
| `preview_optimization` | Compare project feasibility and material needs without creating a pending order. |
| `preview_redesign`, `propose_redesign` | Inspect an existing line or request a local review of a specific dismantle and rebuild plan. Only the player can approve. |
| `propose_optimization` | Inspect a local production problem and propose the full sequence through verification. |
| `supplies`, `propose_work` | Check the engineer and supply chests, then request gathering, manufacturing, deliveries or production lines. |
| `propose_solar`, `propose_block`, `propose_engineer` | Submit a physical build, robot blueprint or companion command. |
| `factory_lookup` | Inspect chests, production, outputs, belts or corpses by item, surface and page. |
| `robot_status`, `preview_network`, `propose_network` | Inspect networks, estimate materials and power or start a reviewed or routine logistics job. |
| `blueprint_parts`, `blueprint_inspect`, `blueprint_preview` | Look up buildings, design new layouts and compare revisions. |
| `propose_build` | Queue physical construction directly from a list of parts. |
| `circuit_scan`, `preview_circuit`, `propose_circuit` | Read signals, check settings and request local review of live circuit changes. |
| `propose_blueprint`, `propose_recovery` | Place or help build a blueprint or retrieve real stacks from a character corpse. |
| `propose_tasks` | Submit a sequence of independent jobs with a result for each. |

The four math tools also appear in the upstream Rust MCP catalog. The Mac uses an isolated working directory for those calculations and the offline `fai-mcp --robonet` geometry planner. The agent can try new inputs but has no arbitrary Lua, shell, file, area demolition or instant-build tool. The single-player workflow covers the above actions. Other upstream multiplayer features remain on their original transport.

The engineering estimates target standard Nauvis recipes, normal quality and sunlight. Production comparisons assume iron and copper plates as inputs where applicable, no modules and stone furnaces. Compare machine demand with the whole grid separately. Actual rates depend on belts, inserters, research, terrain, fuel, fluids and other loads. Treat custom recipes and other surfaces as estimates. Local audits are centered on the current player, up to 128 tiles. The inventory check counts the backpack, excluding logistics storage.

### Connected production lines

Stand near the supply and ask for a product. For example, try `line electronic-circuit 1` near an iron plate belt, copper plates and a powered pole. The engineer can build a copper cable assembler as part of this order. A proposal lists the input locations, connection to the grid, output location, building bill and shortages. Check which existing machines might be affected before approving. Every new connection keeps drawing while the line can accept items.

- The planner looks for normal-quality items on transport belts, in operating or stocked machine outputs and in ordinary, provider or storage chests within 48 tiles. It uses a powered pole within 64 tiles. It can add up to two layers of simple intermediate machines. Supply the ore, coal, plates or other materials needed upstream. A finite chest can run out.
- Each ingredient gets a filtered pickup and a separate belt. The planner routes around obstructions and extends the grid with small poles. Approved connector belts, pickup arms and connecting poles can run alongside existing structures. The main layout keeps the configured clearance. The engineer does not remove or rotate the original belt. If no path fits, try a clear area or a closer feed.
- Choose one to six rows. For one or two ingredients, multiple rows use splitters. Three or four ingredients use long-handed inserters. A slow supply limits throughput. Use unlocked solid recipes for assembling machine 1, or coal-fired stone furnaces for iron plate, copper plate, steel or stone brick. The planner does not build mines, electricity generation, pipes or underground crossings as part of a line.
- Leave out coordinates for automatic siting. An explicit line anchor can be anywhere on the charted current surface. The local search checks sources and power around that site. The engineer checks the planned network, orientation, filters, machine production and each output chest for up to five game minutes. A successful test confirms a first batch. Keep the input feeds stocked for sustained production.

### Commands that work without a model

| In-game command | Result |
| --- | --- |
| `/fai-ask help` | List shortcuts. |
| `optimize distant`, `optimize -340.5 710.5` | Review a distant repair or a particular machine on your surface. |
| `optimize`, `optimize electronic-circuit`, `bots optimize` | Propose an autonomous repair, a specific product or robot-only construction. |
| `/fai-ask power`, `/fai-ask audit` | Estimate headroom or flag repeated starvation and blocked output. |
| `/fai-ask ratio electronic-circuit 2` | Compare machine counts and energy for two circuits per second. |
| `/fai-ask size 900` | Size extra generation in kW with 15% reserve. |
| `/fai-ask spawn`, `/fai-ask follow`, `/fai-ask stop` | Join and follow between jobs, or stop immediately. |
| `craft iron-gear-wheel 3`, `give iron-plate 6` | Request three gears or immediately hand over plates when within reach. |
| `fetch iron-plate 10`, `belt iron-plate 5`, `collect iron-gear-wheel 3` | Gather from storage, belts or machine and line outputs. |
| `refuel coal 10`, `supply iron-plate 5` | Carry items to a nearby boiler or compatible assembler. |
| `line iron-gear-wheel 1` | Find iron plates, route belts and power, build a gear line and check the output. |
| `line iron-plate 1` | Supply a furnace from nearby ore and coal. |
| `row iron-gear-wheel 1` | Build a manually supplied row. Feed the west chest and connect power. |
| `/fai-ask solar 900 60 40` | Propose a solar field for 900 kW plus reserve at absolute X 60, Y 40. The link substation sits north of the anchor. |
| `/fai-ask block iron-plate 6 40 20` | Propose six stone furnaces at X 40, Y 20. Also supports copper-plate. Supply ore and coal. |
| `/fai-ask block steam 2 50 30` | Propose two boilers and four engines. Choose a north-facing shoreline for the pump and supply coal. |

The builder checks placement during planning and again before work. When a review appears, approve it within two minutes of simulation with the button, `approve` or `/fai-approve`. Except for automatic robot selection in optimization, the default is character construction. Prefix a building command with `bots` to request ghosts. A single construction network with robots must cover the whole layout. You still need materials. Standalone blocks, solar fields and manual rows require external connections. Eligible chests across this surface can supply regular jobs. Disable automatic supply or crafting in the game settings to restrict this. The solar tool requires panel, accumulator and substation research. Generated blocks and solar fields can also use distant charted sites on the current surface. Choose clear land away from player structures.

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

- Use **Continue with ChatGPT** to authorize this personal agent in your browser. The agent uses [the official local-app sign-in flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) and the [Responses API](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference). It keeps one registration on this Mac, with private files under `~/Library/Application Support/Factorio Commander`. Tokens are stored with mode 0600. The gateway selects `gpt-6.3-astra` and high reasoning. If the plan catalog explicitly offers adaptive reasoning, the gateway selects that instead. Use `--model` with `serve` for an explicit override. A missing model results in a startup error. Run `logout` to stop the gateway and revoke the session. Reauthorize the same registration after logout.
- The default `serve` uses that plan when authorized. Without it, local commands are available. `--backend local` forces offline mode. For explicit API billing, set `OPENAI_API_KEY` on the Mac or in the ignored repository-root `.env.local` and run `serve --backend api`. No automatic billing switch occurs.
- The Mac constructs new HTTPS requests. It sends the agent instructions, questions, player name, the conversation summary, retained turns, saved objective and progress, selected game facts and tool results. The remote service sees the Mac's network egress, including any VPN, and the authorized account. The relay's address, client headers, game and OS versions, mod list, certificates and link identifiers are excluded. Information typed into chat can still identify you. The Mac caches context in RAM. The transcript lives in your save and grows as you chat. The game can record console messages.
- The gateway reads the model's maximum context from the plan catalog. It estimates usage with `o200k_base` locally and reserves up to 32,000 tokens for reasoning and output. On first use the tokenizer may download its public vocabulary. If unavailable, UTF-8 byte counts give a conservative estimate. The transport accepts typed messages up to 8,000,000 UTF-8 bytes, subject to the model's token budget. Split any single prompt that exceeds it. When history fills the available space, the model summarizes older turns, keeping recent messages verbatim. The game commits that summary only after successful generation. The original transcript remains readable. Summaries can lose details, so verify critical numbers against current game measurements.
- When linked, an unresolved walk can trigger one model choice per game minute, independently of proactive tips. The request contains only in-game coordinates, walking state and numbered open paths with their lengths. It uses the configured backend. The model can only select a listed exit. The Mac waits up to six seconds for this choice. The game has its own fallback if the connection drops.
- Local low-power and production tips run by default while linked. They have a five-minute cooldown per category. A local scan runs every five game minutes. To allow automatic model calls on new findings, explicitly start with `serve --proactive`. These calls consume plan usage or API funds and cannot trigger proposals. Map-enabled chat allows up to 16 planning steps per question. Compaction and context-limit retries can use additional requests. An active goal can trigger automatic model checks while linked, independently of the alert setting. Use `pause goal` to suspend them.
- Factorio exposes [localhost UDP](https://lua-api.factorio.com/latest/classes/LuaHelpers.html#recv_udp) to local processes. Use a trusted Windows PC. The adapter accepts only selected observations and structured work requests. It rejects multiplayer. The single-player transport follows [Serf's UDP approach](https://github.com/stirby/factorio-serf) with its own FC1 request IDs, bounded pull-based reply fragments, and retry handling. The Windows and Mac halves must come from this fork.

### Optional API-key endpoint for other personal apps

Run `dist/venv/bin/python companion/mac/compat.py` separately. It requires the Mac API key. It listens only on `http://127.0.0.1:28444/v1`. Set the client key to the contents of the private `local-app-token` file in the application support directory. For another device use a private SSH port forward if you already have SSH access to the Mac. This endpoint supports model listing and text chat completions with optional streaming. The model is fixed on the Mac. Only roles and text are copied from messages. Images and function calls are rejected. This separate endpoint cannot use ChatGPT plan credentials.

## Verification

```sh
(cd rust && cargo test --locked --lib --test mcp --test agent --test companion && cargo clippy --locked --lib)
rust/target/debug/fai check-mod
find mod -name '*.lua' -exec luac -p {} \;
(cd companion/relay && go vet ./... && GOOS=windows GOARCH=amd64 go vet ./... && go test -race ./... && go build -trimpath -o ../../dist/relay-test .)
dist/venv/bin/python -m pip install ruff mypy
dist/venv/bin/ruff check companion/mac companion/tests
dist/venv/bin/mypy --check-untyped-defs companion/mac
dist/venv/bin/python -m unittest discover -s companion/mac -v
# Optional Docker tests with a local headless Factorio distribution
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --routes-only
dist/venv/bin/python companion/tests/smoke_engine.py --routes-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --circuits-only
dist/venv/bin/python companion/tests/smoke_engine.py --circuits-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --robots-only
dist/venv/bin/python companion/tests/smoke_engine.py --robots-only
dist/venv/bin/python companion/tests/smoke_engine.py --turrets-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --turrets-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --rail-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --freight-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --workshop-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --stock-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --field-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only --redesign-only
dist/venv/bin/python companion/tests/smoke_engine.py --base-only
dist/venv/bin/python companion/tests/smoke_engine.py
```

For the optional engine smoke test, unpack the Linux 2.1 headless distribution under `dist/factorio` and run `dist/venv/bin/python companion/tests/smoke_engine.py` with Docker. It creates a disposable world in a temporary directory, substitutes a player and UDP socket, and calls the real mod handlers and construction queue. A benchmark then exercises actual walking, transfers, crafting, construction, source changes, mixed inventories, power extension and actual production of gears, circuits, plates and inserters. It also checks a ground preview, selection between handcrafting and manufacturing construction belts on the same repair, robot selection and construction by real robots from a provider chest. Add `--base-only` to run without the expansions. GUI widgets and speech devices use test doubles. The harness checks goal steps across reload, cancellation of a reviewed step, long UTF-8 messages, summary persistence across a save reload, paging through distant buildings, production statistics, window placement at two UI scales, drag persistence, migration of an existing draft, shortage details and the live progress counters. The benchmark has no connected player's live chart. A fixture supplies known visible and fogged cells for the real terrain queries. A controlled trip covers 650 tiles, a wall detour, departure packing, a canceled order, a replaced machine, local confirmation of a preview, verified gear production and the walk home. Use `--field-only` for just the initial checks and that trip. The `--routes-only` suite covers rocks, trees, a moving leader, live chart tags, rendered turns, action labels, fog gaps, agent choices, local fallback, rejected digs and cancellation. The rail test checks the live path on both legs of a recovery trip. Use `--redesign-only` to exercise review, cancellation, stale targets, shortages, physical reuse, fresh output, low utilization, multi-section upgrades and recovery from an injected placement failure. The regular client does not use this test world.

To check the update on Windows, name a distant warehouse, ask for a planet-wide search and compare its positions and production figures with the map and statistics screens. Save, reload, run `/fai-link` and ask for the warehouse name again without repeating it. Paste a multiline Russian draft via **+** and inspect the reply using **Older** and **Newer**. Use **Clear** on a test copy and confirm that the next conversation starts fresh.

For a Windows playtest, verify that cancelling an order or letting one expire leaves the save unchanged. Run `follow` without approval. Stamp a blueprint, queue two pickups, save, reload, and confirm `tasks` resumes. Check `recover` with a test corpse and an automatic train. Then ask for a power diagnosis. Try a blocked site before a clear one. Pause and unpause, disconnect with `/fai-unlink`, reload and reconnect. If the relay stops responding, confirm the game was launched with the UDP flag, the console is closed and the simulation is running. Reissue `/fai-link` after changing saves or restarting the relay.
