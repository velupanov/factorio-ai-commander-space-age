-- Build a controlled route and two factories. The player stays at home.
-- After approval, only production ticks and the actual engineer move items.
local function field_start(s, c)
  Work.stop(desktop)
  stage_factory(s, c)
  local f = desktop.force
  for x = 192, 832, 128 do
    s.request_to_generate_chunks({ x, 128 }, 3)
  end
  s.force_generate_chunk_requests()
  local function clear(x1, y1, x2, y2)
    for _, e in pairs(s.find_entities_filtered({ area = { { x1, y1 }, { x2, y2 } } })) do
      if e.type ~= "character" then
        e.destroy()
      end
    end
    local tiles = {}
    for x = x1, x2 do
      for y = y1, y2 do
        tiles[#tiles + 1] = { name = "grass-1", position = { x, y } }
      end
    end
    s.set_tiles(tiles)
  end
  -- The wall detour is a navigation test. Exclude randomly generated
  -- nests just outside the corridor from the character's threat radius.
  for _, e in pairs(s.find_entities_filtered({ area = { { 75, 64 }, { 850, 192 } }, force = "enemy" })) do
    e.destroy()
  end
  clear(180, 111, 710, 146)
  clear(700, 70, 835, 190)
  local function make(n, x, y, recipe)
    return assert(s.create_entity({ name = n, position = { x, y }, force = f, recipe = recipe }))
  end
  for y = 121, 135 do
    make("stone-wall", 450.5, y + 0.5)
  end
  storage.decoys = {}
  for i = 1, 4 do
    -- These nearer stalled machines have no grid or valid input route.
    storage.decoys[i] = make("assembling-machine-1", 240.5 + 6 * i, 142.5, "iron-gear-wheel")
  end
  storage.field_pole = make("small-electric-pole", 746.5, 124.5)
  local grid = make("electric-energy-interface", 744, 124)
  grid.power_production = 500000
  grid.energy = 5000000
  local supply = make("iron-chest", 751.5, 129.5)
  supply.insert({ name = "iron-plate", count = 300 })
  storage.field_target = make("assembling-machine-1", 777.5, 130.5, "iron-gear-wheel")
  storage.home = make("iron-chest", 124.5, 130.5)
  storage.test_leader = { surface = s, connected = true, position = { x = 128, y = 128 } }
  storage.test_phase = "field_ready"
  storage.field_tick = _G.game.tick
end

local function test_field(s, c, phase)
  assert(desktop.position.x == 128 and desktop.position.y == 128)
  local target = storage.field_target
  if phase == "field_ready" and _G.game.tick > storage.field_tick + 45 then
    link(desktop)
    local sid = string.rep("a", 32)
    local function call(cmd, args)
      return dispatch(handlers, desktop, { cmd = cmd, args = args, session = sid }, sid, 45678)
    end
    call("poll")
    local sites = call("repair_sites", { item = "iron-gear-wheel" })
    local found = false
    for _, row in ipairs(sites.rows) do
      if row.x == 777.5 then
        found = true
      end
    end
    assert(found, "missing distant target")
    local order = { action = "optimize", x = 777.5, y = 130.5, surface = s.index, item = "iron-gear-wheel" }
    assert(call("preview_optimization", { surface = s.index + 1, x = 777.5, y = 130.5 }).error == "surface")
    assert(call("preview_optimization", { x = 778.5, y = 199.5 }).error == "site_changed")
    assert(call("preview_optimization", { x = 777.5, y = 130.5, item = "copper-cable" }).error == "site_changed")
    local r = call("preview_optimization", order)
    assert(r.distance > 600 and r.need and r.repair, api.table_to_json(r))
    for k, n in pairs(r.need) do
      assert(storage.home.insert({ name = k, count = n }) == n)
    end
    assert(not pending and not storage.companion_work and c.get_main_inventory().is_empty())
    local query = { action = "optimize", distant = true, item = order.item }
    local blocked = call("preview_optimization", query)
    assert(blocked.error == "searching" and blocked.next_site == 4 and not pending, api.table_to_json(blocked))
    query.site_offset = blocked.next_site
    local auto = call("preview_optimization", query)
    assert(auto.site_x == 777.5 and auto.pack and next(auto.pack), api.table_to_json(auto))
    for _, decoy in ipairs(storage.decoys) do
      decoy.destroy()
    end
    storage.decoys = nil
    assert(call("propose", order).approval)
    assert(not storage.companion_work and pending.site == target)
    action(desktop, "send", "Do it?")
    assert(pending and not storage.companion_work)
    assert(call("poll").event.question == "Do it?")
    assert(call("reply", { message = "Waiting for approval." }).sent)
    assert(pending and not storage.companion_work)
    -- Invalidate the selected machine before approval. A same-position replacement is a different order.
    target.destroy()
    target = assert(s.create_entity({
      name = "assembling-machine-1",
      position = { 777.5, 130.5 },
      force = desktop.force,
      recipe = order.item,
    }))
    storage.field_target = target
    action(desktop, "send", "do it")
    assert(not storage.companion_work and not pending)
    assert(call("propose", order).approval)
    action(desktop, "cancel")
    assert(not storage.companion_work and not pending)
    action(desktop, "send", "Can you check this machine?")
    assert(call("poll").event.question)
    local draft = call("preview_optimization", order)
    assert(not draft.approval and draft.pack and not next(draft.missing))
    assert(call("reply", { message = "I can repair it." }).sent)
    action(desktop, "send", "Do it!")
    assert(pending and pending.site == target and not storage.companion_work)
    assert(Work.progress(desktop, pending).detail:find("777.5", 1, true))
    assert(c.position.x < 140 and c.get_main_inventory().is_empty() and not pending.bots)
    storage.results = pending.line.outputs
    action(desktop, "send", "ВЫПОЛНЯЙ")
    assert(not pending and storage.companion_work.order.site == target)
    storage.test_phase = "field_work"
    storage.field_last = c.position
    log("FIELD_APPROVAL_OK")
  elseif phase == "field_work" then
    assert(target.products_finished > 0, storage.last_report)
    verify_line(s, "iron-gear-wheel")
    assert(Work.progress(desktop).phase == "Walking back")
    assert(storage.field_walk and storage.field_packed)
    assert(c.position.x > 680 and storage.home.get_inventory(defines.inventory.chest).is_empty())
    storage.test_phase = "field_return"
    assert(storage.chart_field)
    log("CHART_FIELD_OK")
    log("DISTANT_REPAIR_OK")
  elseif phase == "field_return" and (c.position.x - 128) ^ 2 + (c.position.y - 128) ^ 2 < 7 ^ 2 then
    storage.test_phase = "begin_redesign"
    log("WALKED_HOME_OK")
  end
end
