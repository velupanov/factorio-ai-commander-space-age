-- Only injected into a temporary copy by smoke_engine.py. Simulate the missing
-- local desktop player/socket while using real Factorio, real handlers and JSON.
local B, api = require("modules.builder"), helpers
local A = require("modules.agent_controller")
local desktop, callbacks, wire, receiver = {}, {}, nil, nil
local commands = {
  add_command = function(name, _, cb)
    callbacks[name] = cb
  end,
}
local events = {}
local real_script = script
local script = {
  on_event = function(ev, cb)
    events[ev] = cb
    if ev == defines.events.on_udp_packet_received then
      receiver = cb
    end
  end,
}
local game = {
  is_multiplayer = function()
    return desktop.multiplayer
  end,
  get_player = function()
    return desktop
  end,
  tick = 100,
}
local helpers = {
  table_to_json = api.table_to_json,
  json_to_table = api.json_to_table,
  send_udp = function(_, payload, _)
    wire = payload
  end,
}

-- Factorio headless has no player GUI. Test callbacks and focus with widget doubles.
local function widget(spec, parent)
  local node = { valid = true, name = spec.name, style = {}, tags = spec.tags, text = spec.text, children = {} }
  node.add = function(opts)
    local child = widget(opts, node)
    if opts.name then
      node[opts.name] = child
    end
    node.children[#node.children + 1] = child
    return child
  end
  node.clear = function()
    node.children = {}
  end
  node.destroy = function()
    parent[node.name] = nil
    node.valid = false
  end
  node.focus = function()
    node.focused = true
  end
  node.force_auto_center = function() end
  node.scroll_to_top = function() end
  node.scroll_to_bottom = function()
    node.scrolled = true
  end
  return node
end
local function click(el, kind)
  local name = kind or defines.events.on_gui_click
  events[name]({ element = el, name = name, player_index = 1 })
end

-- INSERT_MODULE

function M.smoke()
  local s = _G.game.surfaces[1]
  desktop.index, desktop.name, desktop.position = 1, "Alice", { x = 0, y = 0 }
  desktop.surface, desktop.force = s, _G.game.forces.player
  desktop.print = function(msg)
    log(msg)
  end
  desktop.gui = { top = widget({}), screen = widget({}) }
  desktop.display_resolution, desktop.display_scale = { width = 1440, height = 900 }, 1
  desktop.get_item_count = function()
    return 0
  end
  s.request_to_generate_chunks({ 0, 0 }, 2)
  s.force_generate_chunk_requests()
  local function cmd(name, value)
    callbacks["fai-" .. name]({ player_index = 1, parameter = value })
  end
  local index, session = 0, nil
  local function send(name, args, repeat_id, scope, revision)
    if not repeat_id then
      index = index + 1
    end
    local id = ("%08x"):format(index) .. string.rep("f", 24)
    wire = nil
    local payload = "FC1 "
      .. id
      .. " 1\n"
      .. api.table_to_json({
        cmd = name,
        args = args or {},
        session = session,
        turn_id = scope,
        revision = revision,
      })
    receiver({ payload = payload, source_port = 45678, player_index = 1 })
    if not wire then
      return nil
    end
    local parts = { wire:match("\n(.*)$") }
    for i = 2, tonumber(wire:match(" (%d+)\n")) do
      receiver({ payload = "FC1 " .. id .. " " .. i .. "\n", source_port = 45678, player_index = 1 })
      parts[i] = wire:match("\n(.*)$")
    end
    local out = api.json_to_table(table.concat(parts))
    if out.ok then
      return out.data
    end
    return false
  end
  assert(send("poll") == nil)
  desktop.multiplayer = true
  cmd("link")
  assert(send("poll") == nil)
  desktop.multiplayer = false
  storage.companion_history =
    { [1] = { { from = "You", message = "Old question" }, { from = "Engineer", message = "Old answer" } } }
  cmd("link")
  assert(Dialog.page(desktop, { start = 1, last = 1 }).rows[1].answer == "Old answer")
  action(desktop, "clear")
  local w = assert(desktop.gui.screen.fai_engineer_window)
  local field = w.compose.fai_chat_input
  assert(field.focused)
  assert(w.location.x == 12 and w.location.y == 52 and not w.auto_center and not w.activity.visible)
  w.location = { x = 99, y = 131 }
  refresh(desktop)
  assert(w.location.x == 99 and w.location.y == 131)
  assert(w.response.fai_chat_tier.caption == "Normal")
  click(w.response.fai_chat_tier)
  assert(w.response.fai_chat_tier.caption == "Fast")
  field.text = "hello"
  click(field, defines.events.on_gui_confirmed)
  assert(field.text == "" and w.messages.scrolled)
  local poll = assert(send("poll"))
  assert(poll.event.question == "hello" and poll.context.surface == "nauvis")
  session = poll.session
  assert(send("poll", {}, true).event.question == "hello")
  assert(poll.event.tier == "fast" and poll.event.turn_id)
  assert(
    send("answer_status", { turn_id = poll.event.turn_id, phase = "reasoning", tier = "requested", step = 1 }).active
  )
  assert(w.response.phase.caption:find("Reasoning") and w.response.phase.caption:find("Fast"))
  cmd("tier", "normal")
  assert(w.response.fai_chat_tier.caption == "Normal" and w.response.phase.caption:find("Fast"))
  assert(
    not send(
      "answer_status",
      { turn_id = poll.event.turn_id, phase = "untrusted content", tier = "fast", step = 2 }
    ).active
  )
  assert(
    send("answer_status", { turn_id = poll.event.turn_id, phase = "received", tier = "normal", step = 2 }).active
  )
  assert(w.response.phase.caption:find("Normal fallback"))
  assert(
    not send("answer_status", { turn_id = poll.event.turn_id, phase = "reasoning", tier = "fast", step = 1 }).active
  )
  assert(not send("poll").event)
  field.text = "Оптимизируй моё производство"
  click(field, defines.events.on_gui_confirmed)
  local request = send("poll")
  assert(request.event.tier == "normal")
  assert(
    not send("answer_status", { turn_id = poll.event.turn_id, phase = "writing", tier = "fast", step = 2 }).active
  )
  assert(not send("reply", { turn_id = poll.event.turn_id, message = "stale" }).sent)
  assert(
    send("answer_status", { turn_id = request.event.turn_id, phase = "writing", tier = "normal", step = 2 }).active
  )
  assert(w.response.phase.caption:find("Generating"))
  assert(
    request.event.question == "Оптимизируй моё производство"
      and request.context.teammate.autonomous
  )
  assert(send("reply", { message = "Проверяю производство." }).sent)
  assert(w.response.phase.caption:find("Reply ready"))
  cmd("ask", "tier fast")
  assert(w.response.fai_chat_tier.caption == "Fast")
  cmd("tier")
  assert(w.response.fai_chat_tier.caption == "Normal")
  log("STATUS_TIER_OK")
  do
    cmd("ask", "Поставь лазер")
    local current = send("poll").event
    local id = current.turn_id
    local function scoped(cmd, args, rev)
      return send(cmd, args, false, id, rev)
    end
    assert(current.revision == 0)
    local status = { turn_id = id, step = 1, phase = "reasoning", tier = "normal" }
    status.summary = "План [img=bad]"
    status.tools = {
      {
        name = "map_search",
        input = string.rep("я", 125) .. "private",
        output = string.rep("z", 125) .. "secret",
      },
    }
    assert(scoped("answer_status", status, 0).active)
    local details = w.details.body.caption
    assert(
      w.details.visible and details:find("План") and details:find("map_search") and not details:find("%[")
    )
    assert(not details:find("private") and not details:find("secret") and details:find("…"))
    click(w.response.fai_chat_details)
    assert(not w.details.visible)
    click(w.response.fai_chat_details)
    assert(w.details.visible)
    status.summary, status.tools = nil, nil
    assert(scoped("text_part", { kind = "reply", index = 1, final = false, message = "stale" }, 0).received)
    field.text = "Только на севере"
    click(field, defines.events.on_gui_confirmed)
    assert(w.response.phase.caption:find("Updating request") and #queue == 0 and not w.details.visible)
    assert(scoped("map_pin", { op = "add", x = 0, y = 0 }, 0).steered)
    assert(scoped("text_part", { kind = "reply", index = 2, final = true, message = "wrong" }, 0).steered)
    assert(scoped("propose", { action = "blueprint", op = "off" }, 0).steered)
    assert(storage.companion_blueprints.auto)
    cmd("ask", "Пока только план")
    local changed = scoped("answer_status", status, 0)
    assert(changed.steered and not changed.submitted and changed.revision == 2 and #queue == 0)
    assert(
      changed.steering[1] == "Только на севере"
        and changed.steering[2] == "Пока только план"
    )
    assert(scoped("reply", { message = "wrong" }, 1).steered)
    assert(scoped("propose_tasks", { orders = { { action = "come" } } }, 1).steered)
    status.step = 2
    status.summary = "New plan"
    assert(scoped("answer_status", status, 2).active and w.details.visible)
    assert(scoped("reply", { message = "План для севера" }, 2).sent)
    assert(not w.details.visible and w.details.body.caption == "" and not w.response.fai_chat_details.visible)
    log("TRANSIENT_DETAILS_OK")
    assert(scoped("reply", { message = "duplicate" }, 2).interrupted)
    local replies = send("history", { start = 1, last = 2 }).rows
    assert(
      replies[2].question
        == "Поставь лазер\n\nТолько на севере\n\nПока только план"
    )
    assert(replies[2].answer == "План для севера" and not send("poll").event)
    cmd("ask", "Link timeout")
    local lost = send("poll").event
    status.turn_id = lost.turn_id
    assert(send("answer_status", status, false, lost.turn_id, 0).active)
    assert(not send("poll").event and not thinking)
    cmd("ask", "New message")
    assert(send("poll").event.question == "New message")
    assert(send("reply", { message = "old" }, false, lost.turn_id, 0).interrupted)
    assert(send("reply", { message = "received" }).sent)
    -- Restore the first exchange for the long chat and reload tests below.
    Dialog.clear(desktop)
    Dialog.record(desktop, request.event.question, "Проверяю производство.")
    log("STEER_OK")
  end
  do
    local prev = send("history", { start = 1, last = 1 }).rows[1]
    assert(prev.question == request.event.question and prev.answer == "Проверяю производство.")
    click(w.compose.fai_chat_expand)
    local big = string.rep("план⚙\n", 6800) .. "конец"
    w.fai_chat_long.text = big
    click(w.compose.fai_chat_send)
    local event = send("poll").event
    assert(event.question == big and event.dialog.last == 1)
    local part = string.rep("дальше ", 1700)
    assert(send("text_part", { kind = "reply", index = 1, final = false, message = part }).received == 1)
    assert(send("text_part", { kind = "reply", index = 3, final = true, message = "wrong" }) == false)
    assert(send("text_part", { kind = "reply", index = 2, final = true, message = part }).sent)
    assert(w.navigation.fai_chat_newer.enabled)
    click(w.navigation.fai_chat_newer)
    click(w.navigation.fai_chat_older)
    click(w.compose.fai_chat_expand)
    assert(field.visible)
    cmd("unlink")
    cmd("link")
    session = send("poll").session
    local saved = send("history", { start = 1, last = 2 }).rows
    assert(#saved == 2 and saved[2].question == big and saved[2].answer == part .. part)
    assert(send("compact", { through = 3, summary = "invalid" }) == false)
    assert(send("compact", { through = 1, summary = "Задача" }).first == 2)
    assert(send("history", { start = 1, last = 2 }) == false)
    assert(send("history", { start = 2, last = 2 }).rows[1].answer == part .. part)
    cmd("ask", "Какой план?")
    local mem = send("poll").event.dialog
    assert(mem.summary == "Задача" and mem.first == 2 and mem.last == 2)
    assert(send("reply", { message = "Ответ" }).sent)
    assert(send("world").rows[1].surface == s.index)
    assert(send("map_area", { x = 80000, y = 80000 }).total == 0)
    assert(send("map_search", { surface = 888888 }) == false)
    assert(send("statistics", { group = "items", period = "ten_minutes", items = { "iron-plate" } }).total == 1)
    assert(send("statistics", { group = "fluids" }).total >= 0)
    assert(send("statistics", { group = "buildings" }).total >= 0)
    assert(send("statistics", { group = "kills" }).total >= 0)
  end
  assert(send("power").budget.use_w >= 0)
  assert(send("audit").machines >= 0)
  assert(send("production", { items = { "iron-plate" } })["iron-plate"])
  assert(send("inventory", { items = { "iron-plate" } })["iron-plate"] == 0)
  assert(send("reply", { message = "test" }).sent)
  assert(send("research_now") == false)
  assert(send("build") == false)
  assert(send("propose", { action = "spawn" }).error == "no_request")
  assert(send("approve") == false)
  local function order(args)
    cmd("ask", "please " .. args.action)
    local event = assert(send("poll"))
    assert(event.context.catalog and event.context.teammate.selective_approval)
    local res = assert(send("propose", args))
    assert(send("reply", { message = "received" }).sent)
    return res
  end
  assert(order({ action = "spawn" }).started)
  assert(not pending and not w.actions.visible and #send("engineers") == 1)
  local c = A.entity_of("main")
  assert(c and c.get_main_inventory().is_empty())
  assert(order({ action = "follow" }).started)
  assert(not pending and send("engineers")[1].queue == 1)
  assert(send("factory_floor", { items = { "iron-plate" } }).stock)
  assert(not send("preview_optimization", { action = "stop" }).approval and not pending)
  log("ROUTINE_START_OK")
  local e = { action = "solar", entities = { { n = "solar-panel", x = 12.5, y = 12.5 } } }
  for _, o in
    pairs(
      s.find_entities_filtered({ area = { { -8, -8 }, { 30, 26 } }, type = { "tree", "simple-entity", "cliff" } })
    )
  do
    o.destroy()
  end
  local tiles = {}
  for x = -8, 30 do
    for y = -8, 26 do
      tiles[#tiles + 1] = { name = "grass-1", position = { x, y } }
    end
  end
  s.set_tiles(tiles)
  local f = desktop.force
  for _, name in ipairs({
    "solar-panel",
    "iron-chest",
    "inserter",
    "assembling-machine-1",
    "small-electric-pole",
    "iron-gear-wheel",
    "transport-belt",
  }) do
    f.recipes[name].enabled = true
  end
  local tree = assert(s.create_entity({ name = "tree-01", position = { 12.5, 12.5 } }))
  cmd("ask", "Цель — запитать север")
  local first = send("poll")
  assert(first.context.goals and not first.context.goal)
  local function goal_tool(current, a)
    local g = current.context.goal
    if g then
      a.id, a.version = g.id, g.version
    end
    return send("goal_plan", a, false, current.event.turn_id, 0)
  end
  local initial = assert(goal_tool(first, {
    op = "start",
    title = "Запитать север",
    steps = { "Найти площадку", "Поставить панель" },
  }).goal)
  assert(w.objective.visible and w.objective.caption:find("1/2") and w.objective.tooltip:find("панель"))
  assert(send("reply", { message = "Нашёл площадку." }).sent)
  local continuation = send("poll")
  assert(continuation.event.goal_turn and continuation.context.goal.id == initial.id)
  assert(goal_tool(continuation, { op = "start", title = "Other", steps = { "Other" } }).error == "goal_exists")
  local second =
    goal_tool(continuation, { op = "advance", evidence = "Площадка 12.5, 12.5 у дерева" }).goal
  assert(second.step == 2 and #second.completed == 1)
  assert(goal_tool(continuation, { op = "advance", evidence = "stale" }).error == "goal_changed")
  assert(send("propose", { action = "stop" }).error == "goal_unavailable")
  local result = send("propose", e)
  assert(send("reply", { message = "Проверь место." }).sent)
  assert(Goals.snapshot(desktop).status == "review" and not send("poll").event)
  assert(result.approval and result.review_reasons[1] == "clear" and not result.started, api.table_to_json(result))
  assert(w.actions.visible and w.activity.phase.caption == "Awaiting approval")
  click(w.compose.fai_chat_mic)
  local listen = assert(send("poll").listen)
  assert(not send("poll", { voice = { id = listen, draft = "approve" } }).event)
  assert(field.text == "approve" and pending and not storage.companion_work.order)
  field.text = ""
  cmd("approve", "wrong")
  assert(not storage.companion_work.order and pending)
  assert(send("approve") == false)
  cmd("cancel")
  cmd("approve")
  assert(not storage.companion_work.order and tree.valid)
  assert(Goals.snapshot(desktop).status == "paused" and not send("poll").event)
  cmd("ask", "продолжи цель")
  local resumed = send("poll")
  assert(resumed.event.goal_turn and resumed.context.goal.step == 2)
  cmd("ask", "пауза цели")
  assert(send("reply", { message = "stale" }, false, resumed.event.turn_id, 0).interrupted)
  assert(not send("poll").event)
  cmd("ask", "сбросить цель")
  assert(not Goals.snapshot(desktop))
  log("GOAL_REVIEW_OK")
  assert(order(e).approval)
  game.tick = game.tick + 7201
  cmd("approve")
  assert(not storage.companion_work.order and tree.valid)
  assert(order(e).approval)
  click(w.actions.fai_chat_approve)
  assert(storage.companion_work.order and not pending)
  cmd("stop")
  tree.destroy()
  local basic = order(e)
  assert(basic.started and not basic.approval and basic.need["solar-panel"] == 1, api.table_to_json(basic))
  assert(not pending and not w.actions.visible and storage.companion_work.order)
  cmd("stop")
  log("CLEARANCE_REVIEW_OK")
  e.mode = "bots"
  assert(send("propose", e).error == "robots")
  assert(s.count_entities_filtered({ type = "entity-ghost" }) == 0)
  local function check_block(action, specs, x, y)
    for _, o in
      pairs(s.find_entities_filtered({
        area = { { x - 5, y - 5 }, { x + 24, y + 22 } },
        type = {
          "tree",
          "simple-entity",
          "cliff",
        },
      }))
    do
      o.destroy()
    end
    local land = {}
    for i = -5, 24 do
      for j = -5, 22 do
        land[#land + 1] =
          { name = (action == "steam" and j < 0) and "water" or "grass-1", position = { x + i, y + j } }
      end
    end
    s.set_tiles(land)
    for _, spec in ipairs(specs) do
      spec.x = spec.x + x
      spec.y = spec.y + y
      f.recipes[spec.n].enabled = true
    end
    local proposal = order({ action = action, entities = specs })
    assert(proposal and proposal.started and not pending, api.table_to_json({ result = proposal }))
    cmd("stop")
  end
  check_block("iron-plate", api.json_to_table([==[@@iron-plate@@]==]), -38, 10)
  check_block("steam", api.json_to_table([==[@@steam@@]==]), 15, -40)
  local function make(name, x, y)
    return assert(s.create_entity({ name = name, position = { x, y }, force = f }))
  end
  local function step()
    Work.tick(handlers, desktop, desktop.print)
    A.tick()
  end
  assert(c.teleport({ 0, 0 }))
  desktop.character = make("character", 1, 0)
  local human = desktop.character.get_main_inventory()
  desktop.get_main_inventory = function()
    return human
  end
  -- Leave too little for even one gear, so this still exercises Give missing.
  human.insert({ name = "iron-plate", count = 5 })
  local chest = make("iron-chest", 2.5, 2.5)
  chest.insert({ name = "iron-plate", count = 1 })
  local belt = make("transport-belt", 3.5, 1.5)
  assert(belt.get_transport_line(1).insert_at_back({ name = "copper-plate", count = 1 }))
  do
    s.request_to_generate_chunks({ 1024, 1024 }, 1)
    s.force_generate_chunk_requests()
    local far = make("iron-chest", 1024.5, 1024.5)
    far.insert({ name = "copper-plate", count = 77 })
    local distant = send("map_search", { type = "container", x = 1024, y = 1024, radius = 4 })
    assert(distant.total == 1 and distant.rows[1].contents["copper-plate"] == 77)
    assert(send("map_search", { name = "iron-chest" }).total >= 2)
    local many = {}
    for i = 1, 85 do
      many[i] = make("wooden-chest", 1025.5 + i % 10, 1025.5 + math.floor(i / 10))
    end
    local first = send("map_search", { name = "wooden-chest", x = 1030, y = 1030, radius = 12 })
    local second =
      send("map_search", { name = "wooden-chest", x = 1030, y = 1030, radius = 12, offset = first.next_offset })
    assert(first.total == 85 and #first.rows == 80 and first.next_offset == 80)
    assert(#second.rows == 5 and not second.next_offset)
    for _, box in ipairs(many) do
      box.destroy()
    end
    assert(send("map_search", { name = "transport-belt" }).rows[1].name == "transport-belt")
    local found = send("map_search", {})
    assert(found.total >= 3 and found.by_name["iron-chest"] >= 2)
    assert(far.get_item_count("copper-plate") == 77)
    assert(send("map_chunks", {}).total >= 0)
    assert(send("map_area", { x = 0, y = 0 }).total >= 0)
  end
  assert(order({ action = "belt", item = "copper-plate", count = 1 }).started)
  for i = 1, 5 do
    step()
  end
  assert(c.get_item_count("copper-plate") == 1 and belt.get_transport_line(1).get_item_count() == 0)
  local boiler = make("boiler", -2.5, -2)
  chest.insert({ name = "coal", count = 4 })
  local supply = send("supplies", { items = { "coal", "iron-plate" } })
  assert(supply.chests.coal == 4)
  assert(order({ action = "refuel", item = "coal", count = 4 }).started)
  for i = 1, 10 do
    step()
  end
  assert(boiler.get_fuel_inventory().get_item_count("coal") == 4 and chest.get_item_count("coal") == 0)
  cmd("ask", "Цель — собрать комплект")
  local kit = send("poll")
  local started_goal = assert(goal_tool(kit, {
    op = "start",
    title = "Собрать комплект",
    steps = { "Скрафтить три шестерни", "Проверить комплект" },
  }).goal)
  local craft = assert(send("propose", { action = "craft", item = "iron-gear-wheel", count = 3 }))
  assert(send("reply", { message = "Собираю." }).sent)
  assert(Goals.snapshot(desktop).running and not send("poll").event)
  cmd("ask", "Уточни план")
  local edit = send("poll")
  assert(goal_tool(edit, { op = "advance", evidence = "premature" }).error == "goal_busy")
  local changed = goal_tool(
    edit,
    { op = "update", steps = { "Скрафтить три шестерни", "Проверить сундук" } }
  ).goal
  assert(changed.id == started_goal.id and changed.running and changed.version > started_goal.version)
  assert(send("reply", { message = "Уточнил." }).sent)
  assert(craft.missing["iron-plate"] == 5, api.table_to_json(craft))
  assert(craft.started and not pending)
  for i = 1, 6 do
    step()
  end
  assert(c.get_item_count("iron-plate") == 1 and chest.get_item_count("iron-plate") == 0)
  assert(storage.companion_work.order.stage == "waiting")
  refresh(desktop)
  assert(w.activity.visible and w.activity.phase.caption:find("Waiting for supplies"))
  assert(w.activity.detail.caption:find("5 iron%-plate") and w.activity.up_next.caption:find("Handcraft"))
  action(desktop, "give")
  assert(human.get_item_count("iron-plate") == 0 and c.get_item_count("iron-plate") == 6)
  step()
  assert(c.crafting_queue_size > 0)
  refresh(desktop)
  assert(w.activity.gauge.visible and w.activity.gauge.value >= 0 and w.activity.phase.caption:find("Step 2 of 2"))
  assert(send("propose", { action = "stop" }).error == "no_request")
  for i = 1, 85 do
    UI.say(desktop, "message " .. i)
  end
  assert(#storage.companion_history[1] > 85 and w.navigation.fai_chat_older.enabled)
  click(w.options.fai_chat_clear)
  assert(field.text == "")
  click(desktop.gui.top.fai_chat_toggle)
  assert(not desktop.gui.screen.fai_engineer_window)
  desktop.display_scale = 1.5
  cmd("chat")
  local reopened = assert(desktop.gui.screen.fai_engineer_window)
  assert(reopened.location.x == 18 and reopened.location.y == 78 and reopened.activity.visible)
  reopened.compose.fai_chat_input.text = "черновик"
  reopened.activity = nil -- simulate reopening a window saved by 0.3.0
  refresh(desktop)
  assert(desktop.gui.screen.fai_engineer_window.compose.fai_chat_input.text == "черновик")
  assert(Goals.snapshot(desktop).running and not Goals.event(desktop))
  assert(
    #storage.companion_history[1] == 0
      and Dialog.cursor(desktop).last == 0
      and not Dialog.cursor(desktop).summary
      and not pending
  )
  assert(send("reply", { message = "stale" }).relink)
  session = send("poll").session
  cmd("unlink")
  assert(send("poll") == nil)
  Dialog.record(desktop, "One", "Old")
  Dialog.record(desktop, "Сохрани", "Рецепт")
  Dialog.compact(desktop, 1, "First")
  -- Create while crafting, then save. No active link or confirmation token
  -- is restored. The live ghost and an additional job must both survive.
  chest.insert({ name = "wooden-chest", count = 1 })
  local later = assert(Work.prepare(handlers, desktop, { action = "fetch", item = "wooden-chest", count = 1 }))
  local _, started, place = Work.begin(handlers, desktop, later)
  assert(started and place == 1)
  local g = assert(
    s.create_entity({ name = "entity-ghost", inner_name = "wooden-chest", position = { -3.5, 2.5 }, force = f })
  )
  desktop.is_cursor_blueprint = function()
    return true
  end
  M.before_build({ tick = 0, position = g.position, player_index = 1 })
  M.player_built({ tick = 0, entity = g, player_index = 1 })
  -- Untracked ghost from before pairing, distinct from the project above.
  storage.test_old_ghost = assert(
    s.create_entity({ name = "entity-ghost", inner_name = "wooden-chest", position = { -8.5, 26.5 }, force = f })
  )
  storage.test_old_tile = assert(
    s.create_entity({ name = "tile-ghost", inner_name = "stone-path", position = { -8.5, 23.5 }, force = f })
  )
  local saved_pin = Pins.change(desktop, { op = "add", x = 0, y = 0, label = "Точка" })
  assert(saved_pin.id, api.table_to_json(saved_pin))
  storage.test_pin = saved_pin.id
  storage.test_phase = "restore_work"
  log("COMMANDER_SMOKE_OK")
end

-- INSERT_LINES
-- INSERT_FIELD
-- INSERT_REDESIGN
-- INSERT_STOCK
-- INSERT_RAIL
-- INSERT_FREIGHT
-- INSERT_WORKSHOP
-- INSERT_ROBOTS
-- INSERT_TURRETS
-- INSERT_ROUTES
-- INSERT_CIRCUITS
real_script.on_nth_tick(5, function()
  local s = _G.game.surfaces[1]
  desktop.index, desktop.name, desktop.position = 1, "Alice", { x = 0, y = 0 }
  desktop.surface, desktop.force = s, _G.game.forces.player
  desktop.print = function(msg)
    log(msg)
  end
  local c = A.entity_of("main")
  local phase = storage.test_phase
  if _G.game.tick % 15 == 0 then
    RouteMap.tick(storage.agents.main)
  end
  if phase == "restore_work" and not storage.restored then
    assert(not pending and not session and #Work.snapshot().tasks == 3)
    assert(storage.companion_blueprints.queue[1].rows[1].ghost.valid)
    local live = Blueprints.snapshot(desktop).ghosts
    assert(live.total >= 2 and live.tracked == 1 and live.by_name["wooden-chest"] >= 2)
    local found = World.tools.map_search(
      desktop,
      { type = "entity-ghost", name = "wooden-chest", x = -8.5, y = 26.5, radius = 1 }
    )
    assert(found.total == 1 and found.rows[1].name == "wooden-chest" and not found.rows[1].tracked)
    assert(live.tiles >= 1 and live.by_name["stone-path"] >= 1)
    local tiles = World.tools.ghost_search(desktop, { type = "tile-ghost", name = "stone-path" })
    assert(tiles.total == 1 and tiles.rows[1].type == "tile-ghost" and tiles.need["stone-brick"] == 1)
    assert(storage.test_old_tile.destroy())
    assert(storage.test_old_ghost.destroy())
    local pin = Pins.list(desktop, {}).rows[1]
    assert(pin.id == storage.test_pin and pin.label == "Точка")
    assert(Pins.change(desktop, { op = "remove", id = pin.id }).removed == 1)
    log("PIN_RELOAD_OK")
    local g = Goals.snapshot(desktop)
    assert(
      g.title == "Собрать комплект"
        and g.steps[2] == "Проверить сундук"
        and g.running
        and not Goals.event(desktop)
    )
    log("GHOST_RELOAD_OK")
    storage.restored = true
  end
  -- FIELD_ONLY
  if phase:find("^route_") then
    return test_routes(s, c, phase)
  end
  if phase == "begin_rail" then
    rail_start(s, c)
    return
  end
  if phase == "begin_stock" then
    stage_stock(s, c)
    return
  end
  if phase:find("^stock_") then
    desktop.position = storage.test_leader.position
    Factory.tick(desktop)
  end
  if phase:find("^field_") or phase:find("^red_") then
    desktop.position = storage.test_leader.position
  end
  if phase == "field_work" or phase == "field_return" then
    local prev = storage.field_last
    assert(math.abs(prev.x - c.position.x) < 2 and math.abs(prev.y - c.position.y) < 2, "jump during trip")
    storage.field_last = c.position
  end
  local say = function(text)
    storage.last_report = text
    log(text)
  end
  if phase:find("^gun_") then
    return test_turrets(s, c, phase, say)
  end
  if phase:find("^signals_") then
    return test_circuits(s, c, phase, say)
  end
  if phase:find("^robonet_") then
    return test_robots(s, c, phase, say)
  end
  if phase:find("^bench_") then
    return test_workshop(s, c, phase, say)
  end
  if phase:find("^freight_") then
    return freight_test(s, c, phase, say)
  end
  if phase:find("^rail_") then
    return rail_test(s, c, phase, say)
  end
  Work.tick(handlers, desktop, say)
  if phase:find("^stock_") then
    test_stock(s, c, phase)
    return
  end
  if phase == "restore_work" then
    if storage.companion_work.order or #Work.snapshot().tasks > 0 then
      return
    end
    local built = assert(s.find_entity("wooden-chest", { -3.5, 2.5 }))
    assert(c.get_item_count("wooden-chest") == 0)
    built.destroy()
    local g = Goals.snapshot(desktop)
    assert(not g.running and #g.reports == 1 and c.get_item_count("iron-gear-wheel") >= 3)
    for i = 1, 2 do
      local event = assert(Goals.event(desktop))
      local turn = {}
      Goals.open(desktop, turn, event)
      local result = Goals.edit(
        desktop,
        turn,
        { op = "advance", id = g.id, version = g.version, evidence = i == 1 and "3 gears" or "1 chest" }
      )
      g = assert(result.goal)
      Goals.close(desktop, turn, false)
    end
    assert(g.status == "done" and #g.completed == 2 and not Goals.event(desktop))
    Goals.local_command(desktop, "clear goal")
    log("GOAL_RELOAD_OK")
    storage.test_phase = "craft"
    log("SAVED_QUEUE_OK")
    return
  end
  if phase == "red_missing" then
    local o = assert(storage.companion_work.order)
    assert(o.site.valid and not o.rebuilt)
    if o.stage == "waiting" then
      local far = assert(s.find_entity("iron-chest", { 1024.5, 1024.5 }))
      assert(
        far.get_item_count("copper-plate") == 77 and c.position.x < 200,
        "Pointless trip while a mandatory material is missing"
      )
      log("DEFER_BLOCKED_TRIP_OK")
      Work.stop(desktop)
      storage.test_phase = "red_retry"
    end
    return
  end
  if phase == "optimized" then
    assert(c.crafting_queue_size == 0)
  end
  if storage.companion_work and storage.companion_work.order then
    local progress = assert(Work.progress(desktop))
    assert(progress.phase and progress.title and progress.elapsed and progress.path)
    if progress.ratio then
      assert(progress.ratio >= 0 and progress.ratio <= 1)
    end
    storage.stages = storage.stages or {}
    if progress.ratio and progress.ratio > 0 and progress.ratio < 1 then
      storage.stages[storage.companion_work.order.stage] = true
    end
    if phase == "red_row" then
      interrupt_redesign(s)
    end
    if phase == "red_work" and _G.game.tick % 1200 == 0 and storage.rstate.plan.rebuilt then
      for _, v in ipairs(storage.rstate.plan.rebuilt) do
        log(
          "Test output "
            .. v.item
            .. " #"
            .. v.entity.products_finished
            .. " status "
            .. v.entity.status
            .. " at "
            .. v.entity.position.x
        )
      end
    end
    if phase == "field_work" then
      local stage = storage.companion_work.order.stage
      if stage == "traveling" then
        assert(progress.phase:find("Travel") and progress.detail:find("tiles away"))
        if c.position.x > 300 and c.position.x < 600 then
          storage.field_walk = true
          local layer = storage.companion_route_map
          if layer and c.position.x < 400 and #layer.edges > 1 and #layer.arrows > 1 then
            local mark = layer.marks[1]
            assert(mark[1].target.position.x == storage.field_target.position.x)
            assert(mark[3].text:find("Optimize production", 1, true))
            -- The line must go around the real wall at x=450.5.
            for _, edge in ipairs(layer.edges) do
              local from, to = edge[2].from.position, edge[2].to.position
              if from.x < 450.5 and to.x >= 450.5 then
                local y = from.y + (to.y - from.y) * (450.5 - from.x) / (to.x - from.x)
                assert(y < 121 or y > 136, "line through wall")
                storage.chart_field = true
              end
            end
          end
        end
        if not c.get_main_inventory().is_empty() then
          storage.field_packed = true
        end
      end
    end
    if progress.phase:find("Robot construction") then
      storage.stages.robots = true
    end
    return
  end
  if phase == "craft" then
    local memory = Dialog.cursor(desktop)
    assert(memory.first == 2 and memory.last == 2 and memory.summary == "First")
    assert(Dialog.page(desktop, { start = 2, last = 2 }).rows[1].answer == "Рецепт")
    assert(c.get_item_count("iron-gear-wheel") == 3)
    assert(c.get_item_count("iron-plate") == 0)
    local o, r =
      Work.prepare(handlers, desktop, { action = "row", item = "iron-gear-wheel", count = 1, x = 14, y = 7 })
    assert(o, api.table_to_json(r))
    assert(r.need["inserter"] == 2)
    for k, n in pairs(r.need) do
      c.insert({ name = k, count = n })
    end
    storage.config.free_materials = true
    Work.begin(handlers, desktop, o)
    storage.test_phase = "line"
  elseif phase == "line" then
    local machine = assert(s.find_entity("assembling-machine-1", { 17.5, 8.5 }))
    assert(machine.get_recipe().name == "iron-gear-wheel")
    -- Benchmark mode has no connected player and does not update a force chart.
    -- Supply one known chart cell, then use real terrain and entity queries.
    local chart = World.tools.map_area(desktop, { x = 1024, y = 1024 })
    assert((chart.total > 0) == desktop.force.is_chunk_charted(s, { 32, 32 }))
    local function visible(live)
      return {
        surface = s,
        force = {
          is_chunk_charted = function(_, c)
            return c.x == 32 and c.y == 32
          end,
          is_chunk_visible = function()
            return live
          end,
        },
      }
    end
    local fog = World.tools.map_area(visible(false), { x = 1024, y = 1024 })
    assert(fog.total == 1 and not next(fog.rows[1].terrain) and not next(fog.rows[1].resources))
    local live = World.tools.map_area(visible(true), { x = 1024, y = 1024 })
    assert(live.total == 1 and next(live.rows[1].terrain))
    local view = World.tools.world(visible(true), {}).rows[1]
    assert(view.charted == 1 and view.max_x == 1055 and view.visible == 1)
    local chunks = World.tools.map_chunks(visible(false), {})
    assert(chunks.total == 1 and not chunks.rows[1].visible)
    local production = World.tools.statistics(desktop, { group = "items", items = { "iron-gear-wheel" } })
    assert(production.rows[1].name == "iron-gear-wheel")
    local search = World.tools.map_search(desktop, { recipe = "iron-gear-wheel" })
    assert(search.total >= 1 and search.rows[1].recipe == "iron-gear-wheel")
    assert(c.get_item_count("assembling-machine-1") == 0)
    local input = assert(s.find_entity("iron-chest", { 14.5, 8.5 }))
    input.insert({ name = "iron-plate", count = 4 })
    local supply =
      s.create_entity({ name = "electric-energy-interface", position = { 15, 5 }, force = desktop.force })
    assert(supply)
    storage.test_phase = "verify"
  elseif phase == "verify" then
    local output = assert(s.find_entity("iron-chest", { 20.5, 8.5 }))
    if output.get_item_count("iron-gear-wheel") >= 1 then
      local o, r = Work.prepare(handlers, desktop, { action = "collect", item = "iron-gear-wheel", count = 1 })
      assert(o, api.table_to_json(r))
      Work.begin(handlers, desktop, o)
      storage.test_phase = "collected"
    end
  elseif phase == "collected" then
    assert(c.get_item_count("iron-gear-wheel") == 4)
    local o, r = Work.prepare(handlers, desktop, { action = "supply", item = "iron-plate", count = 3 })
    assert(o, api.table_to_json(r))
    c.insert({ name = "iron-plate", count = 3 })
    Work.begin(handlers, desktop, o)
    storage.test_phase = "supplied"
  elseif phase == "supplied" then
    assert(c.get_item_count("iron-plate") == 0)
    assert(storage.agents.main.mate_delivered == 3)
    local roboport = assert(s.create_entity({ name = "roboport", position = { -4, -4 }, force = desktop.force }))
    roboport.energy = 100000000
    assert(
      roboport.get_inventory(defines.inventory.roboport_robot).insert({ name = "construction-robot", count = 1 })
        == 1
    )
    storage.test_phase = "robot"
  elseif phase == "robot" then
    local o, r = Work.prepare(
      handlers,
      desktop,
      { action = "solar", mode = "bots", entities = { { n = "solar-panel", x = 12.5, y = 12.5 } } }
    )
    assert(o, api.table_to_json(r))
    assert(r.missing["solar-panel"] == 1)
    Work.begin(handlers, desktop, o)
    storage.test_phase = "blueprint"
  elseif phase == "blueprint" then
    assert(s.count_entities_filtered({ type = "entity-ghost", ghost_name = "solar-panel" }) == 1)
    assert(s.count_entities_filtered({ name = "solar-panel" }) == 0)
    storage.test_leader = { surface = s, connected = true, position = { x = 2, y = 15 } }
    storage.test_phase = "follow"
  elseif phase == "follow" or phase == "move_again" then
    local prev = storage.last_position or c.position
    assert(math.abs(prev.x - c.position.x) < 2 and math.abs(prev.y - c.position.y) < 2)
    storage.last_position = c.position
    local dest = storage.test_leader.position
    if (dest.x - c.position.x) ^ 2 + (dest.y - c.position.y) ^ 2 <= 36 then
      if phase == "follow" then
        storage.test_leader.position = { x = 24, y = 14 }
        storage.test_phase = "move_again"
      else
        Work.stop(desktop)
        assert(not storage.agents.main.task and #storage.agents.main.tasks == 0)
        log("TEAMMATE_LINE_OK")
        stage_factory(s, c)
      end
    end
  elseif phase == "begin_field" then
    field_start(s, c)
  elseif phase:find("^field_") then
    test_field(s, c, phase)
  elseif phase == "begin_redesign" then
    stage_redesign(s, c, "expand")
  elseif phase:find("^red_") then
    test_redesign(s, c, phase)
  elseif phase ~= "done" then
    test_lines(s, c, phase)
  end
end)
return M
