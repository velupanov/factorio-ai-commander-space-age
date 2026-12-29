local function chart_actions(c)
  -- A long straight path through a hidden column, without creating any world tags.
  local goal = { x = 211.5, y = 128.5 }
  local task = { kind = "mate_pickup", item = "speed-module-2", target = 12, walking = true }
  local fixture = { companion = true, entity = c, goal = goal, task = task }
  RouteMap.tick(fixture)
  local layer = storage.companion_route_map
  assert(#layer.edges == 0 and layer.marks[1][3].text == "Pick up 12 × speed module 2")
  fixture.path = { { x = 143, y = 128.5 }, goal }
  storage.fixture_fog_column = 5
  RouteMap.tick(fixture)
  assert(#layer.edges == 2 and #layer.marks == 1)
  local left, right = layer.edges[1][2], layer.edges[2][2]
  assert(left.to.position.x == 160 and right.from.position.x == 192)
  storage.fixture_fog_column = 6
  RouteMap.tick(fixture)
  assert(#layer.marks == 0 and not right.valid and left.to.position.x == 192)
  storage.fixture_fog_column = nil
  fixture.task = { walking = true, kind = "mate_delivery", item = "coal", count = 10, action = "refuel" }
  fixture.path = { { x = 173, y = 136.5 }, goal }
  RouteMap.tick(fixture)
  assert(layer.marks[1][3].text == "Refuel with 10 × coal")
  assert(left.valid and left.to.position.y == 136.5)
  fixture.path_i = 2
  RouteMap.tick(fixture)
  assert(#layer.edges == 1 and left.to.position.x == goal.x)
  RouteMap.tick(nil)
  assert(not left.valid and not storage.companion_route_map)
  log("CHART_ACTION_OK")
end

local function routes_start(s, c)
  Work.stop(desktop)
  stage_factory(s, c)
  desktop.force.chart_all(s)
  storage.test_phase = "route_begin"
  storage.routes = { start = _G.game.tick }
end

local function test_routes(s, c, phase)
  local a, t = storage.agents.main, storage.routes
  local sid = string.rep("d", 32)
  local function call(cmd, args, turn)
    return dispatch(
      handlers,
      desktop,
      { cmd = cmd, session = sid, args = args or {}, turn_id = turn, revision = 0 },
      sid,
      45678
    )
  end
  local tick = _G.game.tick
  if tick - t.start > 8100 then
    error(phase .. " stalled " .. tostring(a.mate_error) .. " " .. tostring(a.state))
  end
  if t.previous then
    assert(math.abs(t.previous.x - c.position.x) < 2 and math.abs(t.previous.y - c.position.y) < 2, "jump")
  end
  t.previous = c.position
  local function setup(kind, open)
    A.clear("main")
    a.mate_error = nil
    assert(c.teleport({ 128.5, 128.5 }))
    t.previous = c.position
    c.get_main_inventory().clear()
    for _, e in pairs(s.find_entities_filtered({ area = { { 122, 120 }, { 145, 137 } } })) do
      if e ~= c then
        e.destroy()
      end
    end
    local function make(name, x, y, force)
      return assert(s.create_entity({ name = name, position = { x, y }, force = force }))
    end
    t.walls = {}
    if not open then
      for x = 127, 131 do
        for _, y in ipairs({ 127.5, 129.5 }) do
          t.walls[#t.walls + 1] = make("stone-wall", x + 0.5, y, desktop.force)
        end
      end
      t.walls[#t.walls + 1] = make("stone-wall", 127.5, 128.5, desktop.force)
    end
    t.ob = make(kind, 130.5, 128.5, kind == "stone-wall" and desktop.force or "neutral")
    t.spare = make("tree-01", 128.5, 126, "neutral")
    t.destination = { x = 139.5, y = 128.5 }
    t.time = tick
    A.enqueue("main", { kind = "goto", mate = true, journey = true, position = t.destination, radius = 1 })
  end
  local function done()
    return not a.task and #a.tasks == 0
  end
  if phase == "route_begin" then
    if tick - t.start < 240 then
      return
    end
    assert(a.companion)
    setup("huge-rock", true)
    chart_actions(c)
    Pins.track(a)
    t.pin = assert(
      storage.companion_locator,
      "no locator, charted=" .. tostring(c.force.is_chunk_charted(s, { 4, 4 }))
    ).tag
    assert(t.pin.text == "Engineer" and t.pin.icon.name == "repair-pack")
    storage.test_phase = "route_free"
    return
  end
  RouteMap.tick(a)
  local layer = storage.companion_route_map
  if layer and #layer.edges > 0 then
    local first = layer.edges[1][2]
    assert(first.valid and first.render_mode == "chart" and first.from.position.x == c.position.x)
    local mark = layer.marks[#layer.marks]
    assert(mark and mark[3].render_mode == "chart")
    if phase == "route_free" then
      assert(mark[1].target.position.x == t.destination.x and mark[3].text == "Walk here")
      if #layer.edges > 1 then
        t.curve = true
      end
      if #layer.arrows > 0 then
        t.arrow = layer.arrows[1][1]
      end
      t.line, t.text = first, mark[3]
    elseif phase == "route_moving" then
      t.follow_label = mark[3].text:find("Follow you", 1, true)
    end
  end
  Pins.track(a)
  assert(t.pin.valid and t.pin.tag_number == storage.companion_locator.number)
  assert(t.pin.position.x == c.position.x and t.pin.position.y == c.position.y)
  assert(t.spare.valid)
  for _, w in ipairs(t.walls) do
    assert(w.valid)
  end
  if phase == "route_free" and done() then
    assert(not a.mate_error and c.position.x > 138 and t.ob.valid)
    assert(t.curve and t.arrow and t.line and t.text)
    assert(not layer and not t.line.valid and not t.arrow.valid and not t.text.valid)
    log("CLEAN_DETOUR_OK")
    Pins.change(desktop, { op = "clear" })
    assert(t.pin.valid)
    t.pin.text = "Mine"
    Pins.track(a)
    assert(t.pin.valid and t.pin.text == "Mine")
    t.pin = storage.companion_locator.tag
    Pins.track(nil)
    assert(not t.pin.valid and not storage.companion_locator)
    Pins.track(a)
    t.pin = storage.companion_locator.tag
    log("LOCATOR_OK")
    setup("big-rock")
    storage.test_phase = "route_rock"
  elseif phase == "route_rock" and done() then
    assert(
      not a.mate_error and not t.ob.valid and c.position.x > 138 and c.get_item_count("stone") > 0,
      tostring(a.mate_error)
    )
    log("ROCK_WALK_OK")
    setup("tree-01")
    storage.test_phase = "route_tree"
  elseif phase == "route_tree" and done() then
    assert(
      not a.mate_error and not t.ob.valid and c.position.x > 138 and c.get_item_count("wood") > 0,
      tostring(a.mate_error)
    )
    log("TREE_WALK_OK")
    setup("big-rock", true)
    t.ring = {}
    for x = -1, 1 do
      for y = -1, 1 do
        if not (x == 0 and y == 0) and not (x == 1 and y == 0) then
          t.ring[#t.ring + 1] =
            assert(s.create_entity({ name = "big-rock", position = { 128.5 + x * 2, 128.5 + y * 2 } }))
        end
      end
    end
    storage.test_phase = "route_ring"
  elseif phase == "route_ring" and done() then
    assert(not a.mate_error and not t.ob.valid and c.position.x > 138)
    for _, other in pairs(t.ring) do
      assert(other.valid)
    end
    log("ROCK_RING_OK")
    setup("big-rock")
    t.second = assert(s.create_entity({ name = "big-rock", position = { 132.5, 128.5 } }))
    storage.test_phase = "route_dense"
  elseif phase == "route_dense" and done() then
    assert(not a.mate_error and not t.ob.valid and not t.second.valid and c.position.x > 138)
    log("ROCK_CLUSTER_OK")
    setup("big-rock")
    storage.test_phase = "route_stop"
  elseif phase == "route_stop" and a.obstacle then
    assert(Work.progress(desktop).phase == "Mining")
    local label = layer.marks[1][3]
    assert(label.text:find("Mine rock", 1, true))
    Work.stop(desktop)
    assert(not label.valid and not storage.companion_route_map)
    t.time = tick
    storage.test_phase = "route_cancelled"
  elseif phase == "route_cancelled" and tick - t.time > 210 then
    assert(t.ob.valid and not a.obstacle and not a.goal)
    setup("big-rock")
    storage.test_phase = "route_protect"
  elseif phase == "route_protect" and a.obstacle then
    t.protected = assert(c.force.add_chart_tag(s, { position = t.ob.position, text = "[NO_AI:2x2]" }))
    storage.test_phase = "route_tagged"
  elseif phase == "route_tagged" and done() then
    assert(a.mate_error and t.ob.valid)
    t.protected.destroy()
    setup("big-rock")
    c.insert({ name = "iron-plate", count = 100000 })
    storage.test_phase = "route_full"
  elseif phase == "route_full" and done() then
    assert(a.mate_error and t.ob.valid and c.get_item_count("stone") == 0 and a.path_notice)
    setup("tree-01")
    t.ob.minable_flag = false
    storage.test_phase = "route_locked"
  elseif phase == "route_locked" and done() then
    assert(a.mate_error and t.ob.valid)
    setup("stone-wall")
    assert(t.ob.force == desktop.force)
    storage.test_phase = "route_owned"
  elseif phase == "route_owned" and done() then
    assert(a.mate_error and t.ob.valid)
    log("SAFE_WALK_OK")
    setup("huge-rock", true)
    storage.test_phase = "route_choose"
  elseif phase == "route_choose" and a.route then
    link(desktop)
    call("poll")
    a.next_route_help = nil
    a.route.fine = true
    Routes.blocked(a)
    storage.test_phase = "route_auto"
  elseif phase == "route_auto" then
    local poll = call("poll")
    local e = assert(poll.event)
    assert(not poll.context)
    assert(e.alert == "detour" and #e.route.options >= 2 and not Routes.event(desktop))
    local args = { id = e.route.id, choice = 2 }
    assert(not call("route_choice", { id = args.id + 1, choice = 2 }).rerouted)
    assert(call("route_choice", args).rerouted)
    assert(not call("route_choice", args).rerouted)
    storage.test_phase = "route_via"
  elseif phase == "route_via" and done() then
    assert(not a.mate_error and c.position.x > 138 and t.ob.valid)
    setup("huge-rock", true)
    storage.test_phase = "route_manual"
  elseif phase == "route_manual" and a.route then
    assert(call("route_via", {}).error == "no_request")
    action(desktop, "send", "обойди справа")
    local e = call("poll").event
    local status = call("route_status", {}, e.turn_id)
    assert(status.walking and #status.options >= 2)
    local args = { id = status.id, choice = 1 }
    assert(not call("route_choice", args).rerouted)
    assert(call("route_via", args, e.turn_id).rerouted)
    call("reply", { message = "Walking" }, e.turn_id)
    storage.test_phase = "route_final"
  elseif phase == "route_final" and done() then
    assert(not a.mate_error and c.position.x > 138 and t.ob.valid)
    local status = Routes.status(desktop)
    assert(not status.walking and status.x == c.position.x)
    log("ROUTE_AGENT_OK")
    setup("big-rock")
    A.clear("main")
    storage.test_leader = { connected = true, surface = s, position = t.destination }
    A.enqueue("main", { kind = "follow", player = desktop.index, mate_follow = true, distance = 2 })
    storage.test_phase = "route_follow"
  elseif phase == "route_follow" and a.obstacle then
    -- Moving the leader during a dig must not cancel the escape on every tick.
    storage.test_leader.position = { x = 145.5, y = 128.5 }
    storage.test_phase = "route_moving"
  elseif phase == "route_moving" and c.position.x > 143 then
    assert(a.task and a.task.mate_follow and not t.ob.valid)
    assert(t.follow_label)
    log("CHART_WALK_OK")
    log("FOLLOW_ESCAPE_OK")
    setup("huge-rock", true)
    storage.test_phase = "route_offline"
  elseif phase == "route_offline" and a.route then
    a.next_route_help = nil
    a.route.fine = true
    Routes.blocked(a)
    storage.test_phase = "route_timeout"
  elseif phase == "route_timeout" and done() then
    assert(not a.mate_error and c.position.x > 138 and t.ob.valid)
    log("LOCAL_DETOUR_OK")
    storage.test_phase = "done"
  end
end
