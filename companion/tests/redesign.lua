-- Small connected factories on the disposable engine map. All production
-- after approval comes from physical inserters and the engine's own recipes.
local function stage_redesign(s, c, kind)
  Work.stop(desktop)
  stage_factory(s, c)
  local f = desktop.force
  for _, n in ipairs({
    "assembling-machine-2",
    "assembling-machine-3",
    "steel-furnace",
    "fast-inserter",
    "copper-cable",
    "electronic-circuit",
    "iron-gear-wheel",
  }) do
    f.recipes[n].enabled = true
  end
  local function make(n, x, y, d, r)
    return assert(s.create_entity({ name = n, position = { x, y }, force = f, direction = d, recipe = r }), n)
  end
  local grid = make("electric-energy-interface", 141, 123)
  grid.power_production = 5000000
  grid.energy = 5000000
  make("substation", 141, 125)
  storage.test_leader = { surface = s, position = { x = 128, y = 128 }, connected = true }
  storage.rstate = { kind = kind, tick = _G.game.tick }
  local t = storage.rstate
  if kind == "smelt" then
    t.first = make("stone-furnace", 138, 130)
    t.input = make("iron-chest", 137.5, 127.5)
    t.input.insert({ name = "iron-ore", count = 300 })
    make("iron-chest", 138.5, 127.5).insert({ name = "coal", count = 100 })
    t.feeder = make("fast-inserter", 137.5, 128.5, 0)
    make("fast-inserter", 138.5, 128.5, 0)
    make("fast-inserter", 137.5, 131.5, 0)
    t.output = make("iron-chest", 137.5, 132.5)
  elseif kind == "row" then
    make("substation", 141, 138)
    for x = 134, 149 do
      make("transport-belt", x + 0.5, 133.5, 4)
    end
    for x = 135.5, 144.5, 3 do
      make("iron-chest", x, 127.5).insert({ name = "iron-plate", count = 600 })
      make("fast-inserter", x, 128.5, 0)
      local e = make("assembling-machine-1", x, 130.5, 0, "iron-gear-wheel")
      if x == 138.5 then
        t.first = e
      end
      make("fast-inserter", x, 132.5, 0)
      make("fast-inserter", x + 1, 134.5, 0)
      make("iron-chest", x + 1, 135.5)
    end
  elseif kind == "balance" then
    t.first = make("assembling-machine-1", 138.5, 130.5, 0, "copper-cable")
    t.second = make("assembling-machine-2", 142.5, 130.5, 0, "electronic-circuit")
    make("iron-chest", 138.5, 127.5).insert({ name = "copper-plate", count = 300 })
    make("fast-inserter", 138.5, 128.5, 0)
    make("fast-inserter", 140.5, 130.5, 12)
    make("iron-chest", 142.5, 127.5).insert({ name = "iron-plate", count = 300 })
    make("fast-inserter", 142.5, 128.5, 0)
    make("fast-inserter", 142.5, 132.5, 0)
    t.output = make("iron-chest", 142.5, 133.5)
  else
    for x = 133, 148 do
      make("transport-belt", x + 0.5, 127.5, 4)
      make("transport-belt", x + 0.5, 133.5, 4)
    end
    make("iron-chest", 131.5, 127.5).insert({ name = "iron-plate", count = 1000 })
    make("fast-inserter", 132.5, 127.5, 12)
    for x = 133, 136 do
      make("iron-chest", x + 0.5, 125.5).insert({ name = "iron-plate", count = 600 })
      make("fast-inserter", x + 0.5, 126.5, 0)
    end
    make("fast-inserter", 149.5, 133.5, 12)
    make("fast-inserter", 147.5, 134.5, 0)
    make("iron-chest", 147.5, 135.5)
    t.output = make("iron-chest", 150.5, 133.5)
    local function station(x, n)
      make("fast-inserter", x, 128.5, 0)
      make("fast-inserter", x, 132.5, 0)
      return make(n, x, 130.5, 0, "iron-gear-wheel")
    end
    t.first = station(138.5, "assembling-machine-1")
    if kind == "upgrade" then
      t.second = station(142.5, "assembling-machine-2")
    end
  end
  storage.test_phase = "red_ready"
end

-- Exercise a post-build shortage and a player replacing the next section
-- with an identical entity while the engineer verifies this one.
local function interrupt_redesign(s)
  local t = storage.rstate
  if t.interruption and not t.changed and t.plan.post_start then
    t.changed = true
    if t.interruption == "starve" then
      for x = 135.5, 141.5, 3 do
        s.find_entity("iron-chest", { x, 127.5 }).get_inventory(defines.inventory.chest).clear()
      end
    else
      local last = t.plan.sections[2].anchor
      local pos = last.position
      assert(last.destroy())
      t.user_machine = assert(s.create_entity({
        name = "assembling-machine-1",
        position = pos,
        force = desktop.force,
        recipe = "iron-gear-wheel",
      }))
    end
  end
end

local function test_redesign(s, c, phase)
  local t = storage.rstate
  local cmd = { action = "redesign", strategy = t.kind, x = 138.5, y = 130.5, surface = s.index }
  local sid = string.rep("c", 32)
  local function call(name, args)
    return dispatch(handlers, desktop, { cmd = name, args = args, session = sid }, sid, 45678)
  end
  if phase == "red_ready" and _G.game.tick - t.tick > 450 then
    assert(t.first.products_finished > 0, "line must already be running")
    link(desktop)
    call("poll")
    if t.kind == "smelt" then
      cmd.strategy = "upgrade"
      local result = call("propose", cmd)
      assert(result.approval and result.need["steel-furnace"] == 1, api.table_to_json(result))
      if not t.skipped then
        t.input.get_inventory(defines.inventory.chest).clear()
        t.first.get_inventory(defines.inventory.crafter_input).clear()
        c.insert({ name = "steel-furnace", count = 1 })
      end
      t.plan = pending
      action(desktop, "approve")
      assert(storage.companion_work.order == t.plan)
      storage.test_phase = t.skipped and "red_smelt" or "red_low"
      return
    end
    if t.kind == "row" then
      local result = call("propose", cmd)
      assert(
        result.approval
          and result.sections == 2
          and #result.moves == 4
          and result.need["assembling-machine-2"] == 4,
        api.table_to_json(result)
      )
      c.insert({ name = "assembling-machine-2", count = 4 })
      t.plan = pending
      action(desktop, "approve")
      assert(storage.companion_work.order == t.plan)
      storage.test_phase = "red_row"
      return
    end
    if t.kind == "expand" then
      local original = t.first.get_recipe().name
      t.first.minable_flag = false
      assert(call("propose", cmd).error == "redesign" and not pending)
      t.first.minable_flag = true
      local result = call("propose", cmd)
      assert(result.approval and result.reuse["assembling-machine-1"] == 1, api.table_to_json(result))
      assert(result.need["assembling-machine-2"] == 1 and result.need["fast-inserter"] == 2)
      assert(result.extra_x and storage.companion_preview)
      action(desktop, "cancel")
      assert(not pending and t.first.valid and not storage.companion_preview)
      assert(call("propose", cmd).approval)
      t.first.set_recipe("copper-cable")
      action(desktop, "approve")
      assert(not storage.companion_work and t.first.valid)
      t.first.set_recipe(original)
      assert(call("propose", cmd).approval)
      action(desktop, "approve")
      assert(storage.companion_work.order)
      storage.test_phase = "red_missing"
      return
    end
    if t.kind == "balance" then
      cmd.item = "iron-plate"
      assert(call("preview_redesign", cmd).error == "redesign")
      cmd.item = "electronic-circuit"
      assert(call("preview_redesign", cmd).product == "electronic-circuit" and not pending)
    end
    local res = call("propose", cmd)
    assert(res.approval, api.table_to_json(res))
    assert(res.after_rate > res.before_rate and #res.moves == 2)
    if t.kind == "balance" then
      assert(
        not next(res.need) and res.reuse["assembling-machine-1"] == 1 and res.reuse["assembling-machine-2"] == 1
      )
    else
      assert(res.need["assembling-machine-3"] == 1 and not res.need["assembling-machine-2"])
      assert(res.reuse["assembling-machine-2"] == 1 and res.spare["assembling-machine-1"] == 1)
      c.insert({ name = "assembling-machine-3", count = 1 })
    end
    t.plan = pending
    action(desktop, "send", "do it")
    assert(storage.companion_work.order == t.plan)
    if t.kind == "balance" and not t.restored then
      storage.test_failed_placement = true
      storage.test_phase = "red_rollback"
    else
      storage.test_phase = "red_work"
    end
  elseif phase == "red_low" then
    assert(
      t.first.valid
        and c.get_item_count("steel-furnace") == 1
        and storage.last_report:find("Skipped dismantling", 1, true),
      storage.last_report
    )
    t.input.insert({ name = "iron-ore", count = 300 })
    t.skipped, t.tick = true, _G.game.tick
    storage.test_phase = "red_ready"
    log("REDESIGN_LOW_OK")
  elseif phase == "red_smelt" then
    assert(
      not t.first.valid and t.output.valid and t.plan.actual and t.plan.actual > t.plan.prior,
      storage.last_report
    )
    assert(
      s.find_entity("steel-furnace", { 138, 130 })
        and c.get_item_count("stone-furnace") == 1
        and c.get_item_count("steel-furnace") == 0
    )
    log("REDESIGN_FURNACE_OK")
    stage_redesign(s, c, "row")
  elseif phase == "red_row" then
    if t.interruption then
      assert(t.changed and t.plan.index == 1, storage.last_report)
      assert(c.get_item_count("assembling-machine-1") == 3 and c.get_item_count("assembling-machine-2") == 1)
      if t.interruption == "starve" then
        assert(storage.last_report:find("No measured gain", 1, true), storage.last_report)
        assert(t.plan.sections[2].anchor.valid)
        log("REDESIGN_STOP_OK")
        stage_redesign(s, c, "row")
        storage.rstate.interruption = "replace"
      else
        assert(storage.last_report:find("next section changed", 1, true), storage.last_report)
        assert(t.user_machine.valid and t.user_machine.name == "assembling-machine-1")
        log("REDESIGN_STALE_OK")
        storage.test_phase = "begin_stock"
      end
      return
    end
    assert(t.plan.index == 2 and t.plan.actual and t.plan.actual > t.plan.prior, storage.last_report)
    for x = 135.5, 144.5, 3 do
      local e = assert(s.find_entity("assembling-machine-2", { x, 130.5 }))
      assert(e.products_finished > 0 and e.get_recipe().name == "iron-gear-wheel")
    end
    assert(c.get_item_count("assembling-machine-1") == 4 and c.get_item_count("assembling-machine-2") == 0)
    log("REDESIGN_ROW_OK")
    stage_redesign(s, c, "row")
    storage.rstate.interruption = "starve"
  elseif phase == "red_rollback" then
    assert(
      not storage.test_failed_placement and storage.last_report:find("restored", 1, true),
      storage.last_report
    )
    assert(not t.first.valid and not t.second.valid)
    t.first = assert(s.find_entity("assembling-machine-1", { 138.5, 130.5 }))
    t.second = assert(s.find_entity("assembling-machine-2", { 142.5, 130.5 }))
    assert(t.first.get_recipe().name == "copper-cable" and t.second.get_recipe().name == "electronic-circuit")
    assert(c.get_item_count("assembling-machine-1") == 0 and c.get_item_count("assembling-machine-2") == 0)
    t.restored, t.tick = true, _G.game.tick
    storage.test_phase = "red_ready"
    log("REDESIGN_ROLLBACK_OK")
  elseif phase == "red_retry" then
    action(desktop, "send", "How would you redesign this?")
    assert(call("poll").event.question)
    local preview = call("preview_redesign", cmd)
    assert(preview.extra_x and not pending and not storage.companion_work)
    call("reply", { message = "I can move this assembler." })
    action(desktop, "send", "do it")
    assert(pending and pending.refit and not storage.companion_work)
    local box =
      assert(s.create_entity({ name = "iron-chest", position = { 129.5, 129.5 }, force = desktop.force }))
    for k, n in pairs(pending.need) do
      assert(box.insert({ name = k, count = n }) == n)
    end
    t.plan = pending
    action(desktop, "send", "выполняй")
    assert(storage.companion_work.order == t.plan)
    storage.test_phase = "red_work"
  elseif phase == "red_work" then
    assert(not t.first.valid and t.output.valid, storage.last_report)
    assert(t.plan.actual and t.plan.verified == 2, storage.last_report)
    assert(t.plan.actual > t.plan.prior, storage.last_report)
    assert(storage.last_report:find("Verified fresh", 1, true))
    assert(s.find_entity("assembling-machine-2", { 138.5, 130.5 }))
    assert(c.get_item_count("assembling-machine-2") == 0 and c.get_item_count("fast-inserter") == 0)
    if t.kind == "expand" then
      assert(c.get_item_count("assembling-machine-1") == 0)
      local copy = t.plan.refit.extra[1]
      assert(s.find_entity("assembling-machine-1", { copy.x, copy.y }))
      log("REDESIGN_EXPAND_OK")
      stage_redesign(s, c, "balance")
    elseif t.kind == "balance" then
      assert(not t.second.valid and s.find_entity("assembling-machine-1", { 142.5, 130.5 }))
      assert(c.get_item_count("assembling-machine-1") == 0 and t.output.get_item_count("electronic-circuit") > 0)
      log("REDESIGN_BALANCE_OK")
      stage_redesign(s, c, "upgrade")
    else
      assert(not t.second.valid and s.find_entity("assembling-machine-3", { 142.5, 130.5 }))
      assert(c.get_item_count("assembling-machine-1") == 1 and c.get_item_count("assembling-machine-3") == 0)
      log("REDESIGN_REUSE_OK")
      stage_redesign(s, c, "smelt")
    end
  end
end
