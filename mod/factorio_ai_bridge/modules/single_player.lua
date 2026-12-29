-- The network session, voice requests and unapproved proposals are never saved.
local Goals = require("modules.goals")
local Changes = require("modules.task_changes")
local Recipes = require("modules.machine_recipes")
local Pins = require("modules.map_pins")
local RouteMap = require("modules.route_map")
local Routes = require("modules.walk_routes")
local Circuit = require("modules.circuit_work")
local RobotWork = require("modules.robot_work")
local Civil = require("modules.civil_works")
local Preview = require("modules.plan_preview")
local UI = require("modules.companion_ui")
local Dialog = require("modules.dialog")
local World = require("modules.world_map")
local Materials = require("modules.materials")
local Factory = require("modules.factory_state")
local Work = require("modules.teammate")
local Blueprints = require("modules.blueprints")
local M = {}
local port, session, owner, pending, last, queue, next_audit
local handlers, listening, read_aloud, speech, last_poll, thinking
local CHUNK = 48000
local question, incoming, suggestion, compared, submitted
local propose
local answer, sequence = nil, 0
local phases = {
  context = "Reading context",
  steering = "Updating request",
  request = "Waiting for model",
  processing = "Processing",
  reasoning = "Reasoning",
  writing = "Generating",
  received = "Reading response",
  compact = "Compacting chat",
  inspect = "Inspecting factory",
  design = "Checking layout",
  map = "Reading map",
  supplies = "Checking stock",
  order = "Submitting order",
}
local tier_names = { normal = "Normal", fast = "Fast", requested = "Fast requested", ["local"] = "Local" }
local function tier(p)
  return storage.companion_tiers and storage.companion_tiers[p.index] or "normal"
end
local function response_status(p)
  if p.index ~= owner then
    return "Link to chat"
  end
  if answer and thinking then
    local suffix = answer.step > 0 and ("  /  " .. answer.step) or ""
    local name = tier_names[answer.tier] or ""
    if answer.requested == "fast" and answer.tier == "normal" then
      name = "Normal fallback"
    end
    return ("%s%s   ·   %s   ·   %ds"):format(
      phases[answer.phase],
      suffix,
      name,
      math.floor((game.tick - thinking) / 60)
    )
  end
  if #queue > 0 then
    return "Queued   ·   " .. #queue
  end
  if answer and answer.finished and game.tick - answer.finished < 600 then
    local name = answer.tier == "normal" and answer.requested == "fast" and "Normal fallback"
      or tier_names[answer.tier]
    return (answer.failed and "Request stopped" or "Reply ready")
      .. "   ·   "
      .. name
      .. "   ·   "
      .. answer.elapsed
      .. "s"
  end
  return "Ready"
end
local function active()
  return owner and not game.is_multiplayer() and game.get_player(owner)
end
-- Keep approval a local exact command, including when a player uses Cyrillic.
-- The game string library only folds ASCII by default.
local commands_ru = {
  ["одобряю"] = "approve",
  ["одобрить"] = "approve",
  ["подтверждаю"] = "approve",
  ["подтвердить"] = "approve",
  ["отмена"] = "cancel",
  ["отменить"] = "cancel",
  ["стоп"] = "stop",
  ["стой"] = "stop",
  ["иди ко мне"] = "come",
  ["подойди ко мне"] = "come",
  ["ко мне"] = "come",
  ["come here"] = "come",
  ["come to me"] = "come",
  ["очистить"] = "clear",
  ["дать недостающее"] = "give missing",
}
local function command(text)
  local folded = text:lower():gsub("[\208][\144-\175]", function(ch)
    local n = ch:byte(2)
    if n < 160 then
      return string.char(208, n + 32)
    end
    return string.char(209, n - 32)
  end)
  return commands_ru[folded] or folded:gsub("^дать ", "give ")
end

local function say(p, text, asked)
  Dialog.record(p, asked, text)
  UI.say(p, text)
  if read_aloud and session and p.index == owner and #text <= 2000 then
    speech = text
  end
end
local function refresh(p)
  local linked = owner == p.index
  local online = linked and session and last_poll and game.tick - last_poll < (thinking and 54000 or 3600)
  local status = not linked and "Offline" or online and "Connected" or "Waiting for relay"
  if thinking and game.tick - (answer and answer.updated or thinking) > 54000 then
    Goals.close(p, answer, true)
    thinking, answer, question = nil, nil, nil
  end
  local work, plan, headline, step
  if p.gui and p.gui.screen.fai_engineer_window then
    work = Work.progress(p, linked and pending)
    plan, headline, step = Goals.describe(p)
  end
  if linked and Factory.scanning(p) then
    status = status .. "   /   Checking factory stock"
  end
  UI.refresh(p, {
    work = work,
    plan = plan,
    headline = headline,
    step = step,
    linked = linked,
    response = response_status(p),
    details = linked and thinking and answer and answer.details or "",
    busy = thinking ~= nil,
    tier = tier(p),
    online = online or false,
    read = read_aloud,
    listening = listening,
    status = status .. "   /   " .. Work.status(),
    pending = linked and pending and ("Approve " .. pending.action .. (pending.site and (" at (%g, %g)"):format(
      pending.center.x,
      pending.center.y
    ) or "") .. "?    " .. math.ceil((pending.expires - game.tick) / 60) .. " s") or nil,
  })
end
local function reset(index)
  if owner then
    local p = game.get_player(owner)
    if p then
      Goals.restore(p)
    end
  end
  answer = nil
  Blueprints.reset_drafts()
  Circuit.reset()
  Preview.clear()
  question, incoming, suggestion, compared = nil, nil, nil, nil
  owner, queue, pending, session, last, port = index, {}, nil, nil, nil, nil
  listening, read_aloud, speech, last_poll, thinking = nil, false, nil, nil, nil
end
local function link(p)
  Goals.restore(p)
  Blueprints.enable(p)
  Factory.tick(p)
  reset(p.index)
  Dialog.cursor(p)
  UI.open(p)
  UI.say(p, "Waiting for the local relay. Keep the game unpaused.")
  refresh(p)
end
local function approve(p)
  local o = pending
  if p.index ~= owner or not o or o.expires <= game.tick or o.surface ~= p.surface.name then
    say(p, "No current proposal on this surface.")
    return
  end
  pending = nil
  Preview.clear()
  local ok, text, started = pcall(Work.begin, handlers, p, o, true)
  Goals.review_result(p, o, ok and started)
  if not ok then
    log("[Engineer] " .. tostring(text))
  end
  say(p, ok and text or "I could not start that order. Check the site and engineer.")
end
-- Exact local messages only. The remote interface cannot invoke approval.
local proceed = {
  ["do it"] = true,
  ["go ahead"] = true,
  ["do that"] = true,
  ["execute the plan"] = true,
  ["сделай"] = true,
  ["сделай это"] = true,
  ["выполняй"] = true,
  ["приступай"] = true,
  ["делай"] = true,
}
local function execute_text(text)
  return proceed[text:gsub("[%.!]+$", "")] == true
end
local function action(p, id, text)
  if id == "tier" then
    local speed = text or ""
    if speed == "" then
      speed = tier(p) == "fast" and "normal" or "fast"
    end
    if speed ~= "fast" and speed ~= "normal" then
      UI.say(p, "Use /fai-tier fast or /fai-tier normal.")
      return false
    end
    storage.companion_tiers = storage.companion_tiers or {}
    storage.companion_tiers[p.index] = speed
    UI.say(
      p,
      "Next request: " .. tier_names[speed] .. (speed == "fast" and ". Fast uses more of your allowance." or ".")
    )
  elseif id == "link" then
    if owner == p.index then
      reset(nil)
      UI.say(p, "Disconnected.")
    else
      link(p)
    end
  elseif id == "clear" then
    reset(owner)
    UI.clear(p)
    Dialog.clear(p)
    Blueprints.reset_drafts()
    Circuit.reset()
  elseif id == "stop" then
    pending, suggestion = nil, nil
    Preview.clear()
    queue = {}
    thinking, question, submitted, answer = nil, nil, nil, nil
    say(p, Work.stop(p))
  elseif id == "give" then
    say(p, Work.give(p))
  elseif id == "approve" then
    approve(p)
  elseif id == "cancel" then
    Goals.review_result(p, pending, false)
    pending, suggestion = nil, nil
    Preview.clear()
    submitted = true
    say(p, "Proposal cancelled.")
  elseif id == "read" then
    read_aloud = not read_aloud
    speech = read_aloud and "Spoken replies enabled." or false
  elseif id == "mic" and session and not listening then
    listening = { id = tostring(game.tick), start = game.tick }
  elseif id == "send" then
    text = (text or ""):gsub("^%s+", "")
    text = text:match("^.*%S") or ""
    if text == "" or #text > 8000000 then
      UI.say(p, "Enter a message up to 8 MB. Split larger messages before sending.")
      return false
    end
    local cmd = #text <= 500 and command(text) or ""
    if cmd == "tier" or cmd == "tier fast" or cmd == "tier normal" or cmd == "fast" or cmd == "normal" then
      return action(p, "tier", cmd == "tier" and "" or cmd:gsub("^tier ", ""))
    end
    local goal_message, abort = Goals.local_command(p, cmd)
    if goal_message then
      if abort then
        if pending and pending.goal_id then
          pending = nil
          Preview.clear()
        end
        if answer and answer.goal_id and thinking then
          thinking, question, answer, incoming, suggestion = nil, nil, nil, nil, nil
        end
      end
      UI.say(p, goal_message)
      refresh(p)
      return true
    end
    local revised = owner == p.index and Changes.command(p, cmd)
    if revised then
      UI.say(p, text, "You")
      say(p, revised, text)
      suggestion = nil
      if thinking and answer and answer.live and (submitted or answer.goal_id) then
        question = question .. "\n\n" .. text
        answer.details = nil
        answer.steering[#answer.steering + 1] = text
        answer.revised = #answer.steering
        incoming, answer.updated, answer.phase = nil, game.tick, "steering"
      end
      refresh(p)
      return true
    end
    if owner == p.index and execute_text(cmd) then
      if pending then
        UI.say(p, text, "You")
        if pending.action == "optimize" or pending.action == "redesign" then
          return action(p, "approve")
        end
        say(p, "Review the displayed order and click Approve to run it.")
        return true
      elseif suggestion and not thinking and #queue == 0 then
        local draft = suggestion
        suggestion = nil
        UI.say(p, text, "You")
        if compared or draft.expires <= game.tick or draft.args.surface ~= p.surface.index then
          say(p, "Please specify which machine to work on so I can prepare a fresh plan.")
        elseif draft.site and not draft.site.valid then
          say(p, "That machine no longer exists. Please request a new plan.")
        else
          -- Recheck the exact site. A change to existing equipment still needs review.
          local ok, r = pcall(propose, handlers, p, draft.args, draft.site)
          if not ok or not (r.approval or r.started or r.queued) then
            say(p, "I couldn't refresh that plan. Please recheck the site.")
          end
        end
        return true
      end
    end
    local name, n = cmd:match("^give ([%w%-_]+) (%d+)$")
    if cmd == "come" and owner == p.index then
      UI.say(p, text, "You")
      local result = Work.come(handlers, p)
      say(p, result, text)
      refresh(p)
      return true
    end
    if cmd == "tasks" or cmd == "задачи" or cmd == "очередь" then
      UI.say(p, Work.tasks() .. Changes.describe(p))
      return true
    end
    if cmd == "clear" then
      return action(p, "clear")
    end
    if cmd == "give missing" then
      return action(p, "give")
    end
    if cmd == "stay" then
      cmd = "stop"
    end
    if cmd == "approve" or cmd == "cancel" or cmd == "stop" then
      UI.say(p, text, "You")
      return action(p, cmd)
    end
    if name then
      UI.say(p, text, "You")
      say(p, Work.give(p, name, tonumber(n)))
    elseif owner ~= p.index then
      UI.say(p, "Press Link or type /fai-link first.")
      return false
    elseif thinking and answer and answer.live then
      -- A correction supersedes this generation immediately, even while the
      -- old model result, a command or a multipart reply is in transit.
      if #question + 2 + #text > 8000000 then
        UI.say(p, "This request and its updates exceed 8 MB. Shorten the update.")
        return false
      end
      UI.say(p, text, "You")
      question = question .. "\n\n" .. text
      answer.details = nil
      answer.steering[#answer.steering + 1] = text
      answer.updated, answer.phase = game.tick, "steering"
      incoming, suggestion, compared = nil, nil, false
    elseif #queue >= 64 then
      UI.say(p, "64 messages are waiting. Try again shortly.")
      return false
    else
      UI.say(p, text, "You")
      queue[#queue + 1] = { question = text, player = p.name }
    end
  end
  refresh(p)
  return true
end
function M.chat(e)
  if active() and owner == e.player_index and type(e.message) == "string" then
    local text = e.message
    if text:lower():match("^[@!]ai ") then
      text = text:sub(5)
    else
      local cmd = command(text:match("^%s*(.-)%s*$"))
      if cmd ~= "approve" and not ((pending or suggestion) and execute_text(cmd)) then
        return
      end
    end
    action(active(), "send", text)
    return true
  end
end

function M.before_build(e)
  if not game.is_multiplayer() then
    Blueprints.before(game.get_player(e.player_index), e)
  end
end
function M.player_built(e)
  if
    not game.is_multiplayer()
    and e.entity
    and e.entity.valid
    and (e.entity.type == "entity-ghost" or e.entity.type == "tile-ghost")
  then
    Blueprints.placed(game.get_player(e.player_index), e)
  end
end
function M.tick()
  if game.is_multiplayer() then
    return
  end
  if game.tick % 15 == 0 then
    local main = storage.agents and storage.agents.main
    Pins.track(main)
    RouteMap.tick(main)
  end
  if game.tick % 300 == 0 then
    Pins.tick()
  end
  for _, player in pairs(game.connected_players or {}) do
    Factory.tick(player)
  end
  if not pending and storage.companion_preview then
    Preview.clear()
  end
  if active() then
    pcall(helpers.recv_udp, owner)
  end
  if game.tick % 15 ~= 0 then
    return
  end
  for _, p in pairs(game.connected_players or {}) do
    if p.index == owner then
      if pending and (game.tick >= pending.expires or p.surface.name ~= pending.surface) then
        Goals.review_result(p, pending, false)
        pending = nil
        Preview.clear()
        say(p, "Proposal expired.")
      end
      if listening and game.tick - listening.start > 1800 then
        listening = nil
        UI.say(p, "Dictation timed out. Check the relay.")
      end
    end
    Work.tick(handlers, p, function(text)
      say(p, text)
    end)
    refresh(p)
  end
end

function M.alert(power)
  if not session or not active() or #queue > 0 then
    return
  end
  for _, net in ipairs(power.networks or {}) do
    if
      net.sampled > 0
      and net.satisfaction < storage.config.power_threshold
      and power.surface == game.get_player(owner).surface.name
    then
      queue[1] = { alert = "low_power", satisfaction = net.satisfaction }
      break
    end
  end
end

local function snapshot(player)
  local unlocked = {}
  for _, name in ipairs({
    "assembling-machine-1",
    "assembling-machine-2",
    "assembling-machine-3",
    "solar-panel",
    "accumulator",
    "substation",
    "boiler",
    "steam-engine",
    "offshore-pump",
    "pipe",
    "transport-belt",
    "inserter",
    "iron-chest",
    "splitter",
    "long-handed-inserter",
    "small-electric-pole",
    "stone-furnace",
  }) do
    local recipe = player.force.recipes[name]
    unlocked[name] = recipe and recipe.enabled or false
  end
  return {
    x = math.floor(player.position.x),
    y = math.floor(player.position.y),
    surface = player.surface.name,
    surface_index = player.surface.index,
    world_view = true,
    long_chat = true,
    unlocked = unlocked,
    teammate = Work.snapshot(),
    route = Routes.status(player),
    map_pins = true,
    task_changes = true,
    goals = true,
    goal = Goals.snapshot(player),
    recipe_tools = true,
    activity_details = true,
    turret_service = true,
    blueprints = Blueprints.snapshot(player),
    catalog = Factory.summary(player),
  }
end

local errors = {
  draft_grid = "Check part centers. Odd dimensions use half tiles, even dimensions use whole tiles.",
  uncharted = "This site is outside the charted area. Explore it before planning construction.",
  recipe_fixed = "This machine has a fixed or automatic recipe.",
  recipe_target = "The selected machine or ghost changed. Scan this site again.",
  recipe_busy = "This machine is crafting. Wait until it is idle.",
  recipe_stock = "Empty the machine and its modules before changing the recipe.",
  recipe_fluids = "The machine contains fluid. Drain it before changing the recipe.",
  recipe_controlled = "This recipe is controlled by a circuit.",
  recipe_locked = "Research this recipe before setting it on a live machine.",
  recipe_machine = "The machine does not accept this recipe category.",
  recipe_unknown = "No such recipe. Check the recipe catalog.",
  recipe_rejected = "The machine did not retain that recipe. Check ports and configuration.",
  beacon_slots = "Not enough empty compatible beacon slots. Check the target and module type.",
  rail_route = "No clear, charted route. Try a different grid connection or track endpoints at least 60 tiles apart.",
  ore = "No suitable explored solid resource patch. Specify the deposit coordinates.",
  no_turrets = "No accessible laser or flamethrower turrets in that area.",
  cursor_busy = "Empty your cursor for a reusable blueprint.",
  circuit_logic = "Invalid signal, operation or managed combinator. Inspect the settings first.",
  circuit_scan = "Scan the current endpoints before changing a live circuit.",
  circuit_wire = "Check wire color, ports, existing links and endpoint IDs.",
  circuit_reach = "Wire too long or still attached to an omitted device. Add a relay or disconnect first.",
  direct_part = "This prototype has no usable placement item.",
  custom_only = "Direct construction needs a new custom design.",
  train_changed = "Select a stationary manual train without passengers, interrupts or a group and two uniquely named connected stops.",
  corpse = "No eligible character corpse with items on this surface.",
  blueprint = "Hold a configured blueprint, select a book page or specify its backpack slot.",
  draft_edit = "Invalid blueprint edit. Inspect the selection and choose compatible parts.",
  draft_changed = "The draft expired or the selected blueprint changed. Preview it again.",
  draft_site = "No safe site for this layout. Check grid snapping or try a different site.",
  blueprint_size = "Choose a nonempty blueprint with available prototypes.",
  no_ghosts = "No new buildable ghosts here. Check the projects and placement items.",
  redesign = "No safe redesign found. Select a connected normal-quality assembler or stone furnace without modules, wires or a locked recipe. Check research and room for expansion.",
  healthy = "No safe repair found. Specify an existing problem machine or a production line to expand.",
  site_changed = "That location needs an owned, stalled assembler, furnace or dry boiler with a supported repair.",
  no_distant = "No supported stalled machine found beyond 48 tiles on this surface.",
  splitter = "Research Logistics for splitters or request just one row.",
  line_range = "Choose an integer line anchor on this surface.",
  grid = "I need a nearby powered electric pole. Check generation and connect a pole within 64 tiles.",
  route = "No safe route for all belts and power poles. Try a different site or clear a path near the source.",
  feeds = "Missing nearby input sources.",
  complex = "This chain needs more upstream machines. Build an intermediate line first.",
  dense = "Too many nearby entities. Move to the edge of the factory.",
  robot_start = "Choose an existing active robot network first.",
  robot_route = "No safe powered route. Check free space, obstacles and radar coverage.",
  robot_size = "Choose a smaller robot service area with center and radius.",
  robot_covered = "No new placements needed in this area.",
  robot_research = "Research the logistic system to use requester chests.",
  robot_filter = "This item uses a shared or managed filter. Choose an independent request slot.",
  robot_perimeter = "No walls or gun turrets in that area.",
  robots = "The entire blueprint needs coverage from one network with construction robots.",
  conflict = "Placement blocked or already built. Choose another site.",
  busy = "I'm busy. Use Stop before replacing this order.",
  locked = "Required buildings have not been researched.",
  surface = "The engineer is on another surface or force.",
  recipe = "I cannot handcraft this recipe. Check research or request a line.",
  line = "Choose an unlocked, single-product recipe for assembling machine 1 with solid inputs.",
  target = "No nearby machine accepts that item right now.",
  range = "Check both coordinates and the rotation on this surface.",
  item = "Use a regular item and a whole count within bounds.",
}
propose = function(h, p, a, expected)
  local goal_id = thinking and Goals.current(p, answer)
  if thinking and answer and answer.goal_id and (not goal_id or a.action == "stop") then
    return { error = "goal_unavailable" }
  end
  if pending and pending.expires <= game.tick then
    Goals.review_result(p, pending, false)
    pending = nil
    Preview.clear()
  end
  suggestion = nil
  if a.action == "set_recipe" and a.ghost == true then
    if not question or not thinking or submitted then
      return { error = "no_request" }
    end
    local result, text = Recipes.ghost(p, a)
    if result.started then
      if goal_id then
        answer.goal_work = true
      end
      submitted = true
      say(p, text)
    end
    return result
  end
  if a.action == "come" then
    if not question or not thinking or submitted then
      return { error = "no_request" }
    end
    local text, started = Work.come(h, p)
    if not started then
      return { error = "surface" }
    end
    submitted = true
    say(p, text)
    return { started = true }
  end
  if a.action == "blueprint" or (a.action == "fortify" and (a.op == "mark" or a.op == "blueprint")) then
    if not question or not thinking or submitted then
      return { error = "no_request" }
    end
    local submit = a.action == "blueprint" and Blueprints.submit or Civil.mark
    local blueprints = storage.companion_blueprints
    local before = blueprints and #blueprints.queue or 0
    local result, text = submit(p, a)
    if result.started or result.marked then
      if goal_id then
        answer.goal_work = true
        local jobs = storage.companion_blueprints and storage.companion_blueprints.queue or {}
        for i = before + 1, #jobs do
          jobs[i].goal_id = goal_id
          if jobs[i].group then
            jobs[i].group.goal_id = goal_id
          end
        end
      end
      submitted = true
    end
    if text then
      say(p, text)
    elseif errors[result.error] then
      UI.say(p, errors[result.error])
    end
    return result
  end
  local o, res = Work.prepare(h, p, a)
  if expected and (not o or o.site ~= expected) then
    return { error = "site_changed" }
  end
  if not o then
    if res.feeds then
      UI.say(
        p,
        "I need a belt, machine output or a stocked supply chest within 48 tiles for "
          .. Materials.list(res.feeds)
          .. "."
      )
    elseif errors[res.error] then
      UI.say(p, errors[res.error])
    end
    return res
  end
  o.goal_id = goal_id
  o.previous = storage.companion_work and storage.companion_work.order
  if not o.review then
    -- No work from passive polls, unsolicited RPCs or a second call on the same turn.
    -- The only other entry point is the player's local follow-up to a specific preview.
    if not expected and (not question or not thinking or submitted) then
      return { error = "no_request" }
    end
    if not expected then
      submitted = true
    end
    local text, started, queued, joined = Work.begin(h, p, o)
    if not started then
      say(p, text)
      return { error = "busy" }
    end
    if goal_id then
      answer.goal_work = true
    end
    if joined then
      res = { combined = joined }
    end
    res.started, res.queued = not queued, queued
    if pending and o.action == "stop" then
      pending = nil
      Preview.clear()
    end
    Dialog.record(p, queued and "Order queued" or "Order started", o.description)
    UI.say(p, o.description .. " " .. text, "Engineer")
    refresh(p)
    return res
  end
  if pending then
    return { error = "pending" }
  end
  o.expires = game.tick + 7200
  pending = o
  Goals.review(p, o)
  local ok, err = pcall(Preview.show, p, o)
  if not ok then
    Preview.clear()
    log("[Engineer] Preview: " .. tostring(err))
  end
  res.approval = true
  if thinking and answer then
    answer.review = true
    if goal_id then
      answer.goal_work = true
    end
  end
  Dialog.record(p, "Order preview (requires local approval)", o.description)
  local instruction = (o.action == "optimize" or o.action == "redesign")
      and " Type do it, approve or cancel within two game minutes."
    or " Type approve or cancel within two game minutes."
  UI.say(p, o.description .. instruction, "Order")
  refresh(p)
  return res
end
local function dispatch(h, p, r, id, source)
  local cmd, a = r.cmd, r.args or {}
  if cmd == "poll" and not session then
    port, session, next_audit = source, id, game.tick + 18000
    UI.say(p, "Connected. Ask me to follow you or give me a job.")
  end
  if not session or source ~= port or (cmd ~= "poll" and r.session ~= session) then
    return { relink = true }
  end
  if cmd == "poll" then
    last_poll = game.tick
    if listening and type(a.voice) == "table" and a.voice.id == listening.id and r.session == session then
      listening = nil
      if type(a.voice.draft) == "string" and #a.voice.draft > 0 and #a.voice.draft <= 2000 then
        UI.draft(p, a.voice.draft)
      else
        UI.say(p, "No speech recognized. Check the Windows desktop recognizer and microphone.")
      end
    end
    -- Only an idle gateway polls. A previous generation can remain here
    -- after a transport timeout. Never let it swallow future messages.
    if thinking and answer and answer.live then
      Goals.close(p, answer, true)
      thinking, question, answer, incoming, suggestion = nil, nil, nil, nil, nil
      UI.say(p, "Reply interrupted. Check Tasks before resending. Accepted work stays active.")
    end
    local event = table.remove(queue, 1)
    if not event and not pending and not thinking then
      event = Routes.event(p) or Goals.event(p)
    end
    if event and event.question then
      question, thinking, submitted = event.question, game.tick, false
      sequence = sequence + 1
      event.turn_id, event.tier, event.revision = sequence, tier(p), 0
      answer = {
        id = sequence,
        updated = game.tick,
        phase = "context",
        step = 0,
        tier = "local",
        requested = event.tier,
        steering = {},
      }
      suggestion, compared = nil, false
      Goals.open(p, answer, event)
      event.dialog = Dialog.cursor(p)
    end
    if not event and game.tick >= next_audit and not pending then
      event = { alert = "audit" }
      next_audit = game.tick + 18000
    end
    local speak = speech
    speech = nil
    return {
      session = session,
      event = event,
      context = event and event.alert ~= "detour" and snapshot(p) or nil,
      listen = listening and listening.id,
      speak = speak,
    }
  end
  -- Check every scoped RPC, including layout fragments, proposals and replies,
  -- against the latest human input before dispatching it.
  if r.turn_id ~= nil or (thinking and answer and answer.live) then
    if not thinking or not answer or r.turn_id ~= answer.id then
      return { interrupted = true }
    end
    if r.revision ~= #answer.steering then
      return {
        steered = true,
        revision = #answer.steering,
        steering = answer.steering,
        submitted = submitted == true or answer.review == true,
        dialog = Dialog.cursor(p),
        goal = Goals.snapshot(p),
      }
    end
  end
  if cmd == "answer_status" then
    if
      not thinking
      or not answer
      or answer.id ~= a.turn_id
      or not phases[a.phase]
      or not tier_names[a.tier]
      or type(a.step) ~= "number"
      or a.step % 1 ~= 0
      or a.step < answer.step
      or a.step > 1000
    then
      return { active = false }
    end
    if r.turn_id and (a.step > 0 or a.phase == "compact") then
      answer.live = true
    end
    if a.summary ~= nil or a.tools ~= nil then
      answer.details = UI.details(a)
    end
    answer.phase, answer.tier, answer.step, answer.updated = a.phase, a.tier, a.step, game.tick
    last_poll = game.tick
    refresh(p)
    return { active = true }
  end
  if a.turn_id and (not thinking or not answer or a.turn_id ~= answer.id) then
    return { sent = false }
  end
  if cmd == "text_part" or cmd == "layout_part" then
    local layout = cmd == "layout_part"
    if layout then
      assert(a.kind == "blueprint_preview" or a.kind == "propose")
    else
      assert(a.kind == "reply" or a.kind == "compact")
    end
    if a.index == 1 then
      incoming = { kind = a.kind, through = a.through, parts = {}, size = 0 }
    end
    assert(incoming and incoming.kind == a.kind and incoming.through == a.through)
    assert(#incoming.parts + 1 == a.index and type(a.message) == "string" and #a.message > 0)
    incoming.size = incoming.size + #a.message
    assert(incoming.size <= 10000000 and a.index <= 1600)
    incoming.parts[a.index] = a.message
    if not a.final then
      return { received = a.index }
    end
    cmd = incoming.kind
    local message = table.concat(incoming.parts)
    incoming = nil
    if layout then
      a = helpers.json_to_table(message)
      assert(type(a) == "table")
      if cmd == "propose" then
        local allowed = {
          blueprint = true,
          circuit = true,
          solar = true,
          steam = true,
          ["iron-plate"] = true,
          ["copper-plate"] = true,
        }
        assert(allowed[a.action])
      end
    else
      a.message = message
    end
  end
  if cmd == "history" then
    return Dialog.page(p, a)
  end
  if cmd == "compact" then
    return Dialog.compact(p, a.through, a.summary or a.message)
  end
  if cmd == "reply" then
    assert(type(a.message) == "string")
    if a.record == false then
      UI.say(p, a.message)
    else
      say(p, a.message, question)
    end
    if answer and thinking then
      Goals.close(p, answer, a.record == false)
      answer.elapsed = math.floor((game.tick - thinking) / 60)
      answer.finished = game.tick
      answer.steering, answer.details = nil, nil
      answer.failed = a.record == false
    end
    thinking, question, incoming = nil, nil, nil
    refresh(p)
    return { sent = true }
  end
  if cmd == "blueprint_inspect" or cmd == "blueprint_preview" then
    return Blueprints.read(p, a, cmd == "blueprint_preview")
  end
  if cmd == "recipe_catalog" then
    return Recipes.catalog(p, a)
  end
  if cmd == "goal_plan" then
    if not question or not thinking or not answer or submitted or pending or r.turn_id ~= answer.id then
      return { error = "no_request" }
    end
    local result = Goals.edit(p, answer, a)
    if result.goal then
      refresh(p)
    end
    return result
  end
  if cmd == "task_targets" then
    return Changes.list(p, a)
  end
  if cmd == "revise_task" then
    if
      not question
      or not thinking
      or not answer
      or (answer.goal_turn and #answer.steering == 0)
      or answer.revised == #answer.steering
    then
      return { error = "no_request" }
    end
    local result, text = Changes.revise(p, a)
    if result.updated then
      answer.revised = #answer.steering
      submitted, suggestion = true, nil
      say(p, text)
      refresh(p)
    end
    return result
  end
  if cmd == "route_status" then
    return Routes.status(p, true)
  end
  if cmd == "route_via" then
    if not question or not thinking or not answer or r.turn_id ~= answer.id then
      return { error = "no_request" }
    end
    return Routes.choose(p, a, false)
  end
  if cmd == "route_choice" then
    if thinking or pending or #queue > 0 then
      return { error = "stale_route" }
    end
    return Routes.choose(p, a, true)
  end
  if cmd == "map_pins" then
    return Pins.list(p, a)
  end
  if cmd == "map_pin" then
    if not question or not thinking then
      return { error = "no_request" }
    end
    return Pins.change(p, a)
  end
  if cmd == "turret_scan" then
    return Blueprints.turret_scan(p, a)
  end
  if cmd == "blueprint_parts" then
    return Blueprints.parts(p, a)
  end
  if cmd == "circuit_scan" then
    return Circuit.scan(p, a)
  end
  if cmd == "circuit_preview" and a.action == "circuit" then
    local _, report = Work.prepare(h, p, a)
    return report
  end
  if cmd == "robot_survey" then
    return RobotWork.scan(p, a)
  end
  if cmd == "robot_preview" then
    if a.action ~= "network" then
      return { error = "item" }
    end
    local plan, report = Work.prepare(h, p, a)
    if plan then
      report.requires_review = plan.review
    end
    return report
  end
  if cmd == "factory_lookup" then
    return Factory.lookup(p, a)
  end
  if World.tools[cmd] then
    return World.tools[cmd](p, a)
  end
  if cmd == "factory_floor" then
    assert(type(a.items) == "table" and #a.items <= 12)
    return Work.floor(p, a.items)
  end
  if cmd == "defense_scan" or cmd == "rail_overview" then
    return Civil.read(p, cmd, a)
  end
  if cmd == "preview_freight" then
    if a.action ~= "rail" and a.action ~= "freight" then
      return { error = "item" }
    end
    local _, res = Work.prepare(h, p, a)
    return res
  end
  if cmd == "repair_sites" then
    return Work.sites(p, a)
  end
  if cmd == "preview_optimization" or cmd == "preview_redesign" then
    local args = {
      action = cmd == "preview_redesign" and "redesign" or "optimize",
      strategy = a.strategy,
      capacity = a.capacity,
      item = a.item,
      mode = a.mode,
      x = a.x,
      y = a.y,
      surface = a.surface,
      distant = a.distant,
      site_offset = a.site_offset,
    }
    local o, result = Work.prepare(h, p, args)
    if o and question and not pending then
      local e = o.site or o.destination or (o.line and o.line.target)
      if e then
        if suggestion then
          compared = true
        end
        suggestion = {
          site = e,
          expires = game.tick + 7200,
          args = {
            action = o.action,
            strategy = o.refit and o.refit.strategy,
            capacity = o.refit and o.refit.capacity,
            item = o.item,
            mode = a.mode,
            x = e.position.x,
            y = e.position.y,
            surface = p.surface.index,
          },
        }
      end
    end
    return result
  end
  if cmd == "propose_tasks" then
    if not question or not thinking or submitted then
      return { error = "no_request" }
    end
    assert(type(a.orders) == "table" and #a.orders >= 1 and #a.orders <= 32)
    local results = {}
    for i, order in ipairs(a.orders) do
      if type(order) ~= "table" or order.action == "stop" then
        results[i] = { error = "item" }
      else
        local ok, result = pcall(propose, h, p, order)
        results[i] = ok and result or { error = "item" }
      end
      submitted = false
    end
    submitted = true
    return { results = results }
  end
  if cmd == "propose" then
    return propose(h, p, a)
  end
  local q = { surface = p.surface.name }
  if cmd == "power" then
    q.surface = World.surface(p, a).name
    return { surface = q.surface, budget = h.power_budget(q), sample = h.power(q) }
  end
  if cmd == "audit" then
    q.center, q.radius = p.position, math.min(128, math.max(8, tonumber(a.radius) or 64))
    return h.audit_existing_factory(q)
  end
  if cmd == "production" then
    assert(type(a.items) == "table" and #a.items <= 24)
    q.items = a.items
    return h.production(q)
  end
  if cmd == "supplies" then
    assert(type(a.items) == "table" and #a.items <= 24)
    return Work.supplies(p, a.items)
  end
  if cmd == "inventory" then
    local counts = {}
    assert(type(a.items) == "table" and #a.items <= 24)
    for _, item in ipairs(a.items) do
      if prototypes.item[item] then
        counts[item] = p.get_item_count(item)
      end
    end
    return counts
  end
  if cmd == "engineers" then
    return h.agent_status({})
  end
  error("Unknown command")
end

local function packet(h, e)
  local p = active()
  if not p or e.player_index ~= owner then
    return
  end
  local id, index, body = e.payload:match("^FC1 (%x+) (%d+)\n(.*)$")
  if not id or #id ~= 32 or #body > CHUNK then
    return
  end
  index = tonumber(index)
  if not last or last.id ~= id or last.port ~= e.source_port then
    if index ~= 1 then
      return
    end
    local ok, data = pcall(function()
      return dispatch(h, p, helpers.json_to_table(body), id, e.source_port)
    end)
    local encoded, out = pcall(helpers.table_to_json, { ok = ok, data = ok and data or nil })
    if not encoded or #out > 1399 * CHUNK then
      out = '{"ok":false}'
    end
    local parts, start = {}, 1
    while start <= #out do
      local stop = math.min(start + CHUNK, #out + 1)
      while stop <= #out and out:byte(stop) >= 128 and out:byte(stop) < 192 do
        stop = stop - 1
      end
      parts[#parts + 1] = out:sub(start, stop - 1)
      start = stop
    end
    last = { port = e.source_port, id = id, parts = parts }
  end
  if last.parts[index] then
    local header = ("FC1 %s %d %d\n"):format(id, index, #last.parts)
    helpers.send_udp(e.source_port, header .. last.parts[index], owner)
  end
end

function M.register(h)
  handlers = h
  local function add(name, help, cb)
    commands.add_command("fai-" .. name, help, function(e)
      if e.player_index and not game.is_multiplayer() then
        cb(game.get_player(e.player_index), e)
      end
    end)
  end
  add("link", "Connect to the local single-player relay.", link)
  add("tier", "Switch speed for the next request. Use fast or normal.", function(p, e)
    action(p, "tier", command(e.parameter or ""))
  end)
  add("chat", "Open the engineer window.", function(p)
    UI.open(p)
    refresh(p)
  end)
  add("unlink", "Disconnect the relay.", function(p)
    if p.index == owner then
      action(p, "link")
    end
  end)
  add("ask", "Send a message to the engineer.", function(p, e)
    action(p, "send", e.parameter)
  end)
  add("approve", "Approve the displayed order once.", function(p, e)
    if not e.parameter or e.parameter == "" then
      action(p, "approve")
    end
  end)
  add("cancel", "Discard the pending proposal.", function(p)
    action(p, "cancel")
  end)
  add("stop", "Stop active work and clear the queue.", function(p)
    action(p, "stop")
  end)
  local function gui(e)
    if game.is_multiplayer() then
      return
    end
    local p = game.get_player(e.player_index)
    UI.handle(p, e, function(id, text)
      return action(p, id, text)
    end)
    if not p.gui.screen.fai_engineer_window then
      listening = nil
    end
    refresh(p)
  end
  script.on_event(defines.events.on_gui_click, gui)
  script.on_event(defines.events.on_gui_confirmed, gui)
  script.on_event(defines.events.on_udp_packet_received, function(e)
    pcall(packet, h, e)
  end)
end
return M
