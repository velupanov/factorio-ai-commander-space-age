local function workshop_start(s, c)
  freight_start(s, c)
  local t = storage.freight
  t.human = assert(s.create_entity({ name = "character", position = { 344, 104 }, force = desktop.force }))
  storage.test_leader.position = t.human.position
  storage.test_leader.character = t.human
  storage.test_phase = "bench_start"
end

local function test_workshop(s, c, phase, say)
  local t = storage.freight
  desktop.character = t.human
  desktop.position = t.human.position
  desktop.get_main_inventory = function()
    return t.human.get_main_inventory()
  end
  local human = desktop.get_main_inventory()
  local inv = c.get_main_inventory()
  local function order(act, item, n)
    local o, r = Work.prepare(handlers, desktop, { action = act, item = item, count = n })
    assert(o and not o.review, api.table_to_json(r))
    local text, started, index, combined = Work.begin(handlers, desktop, o)
    assert(started, text)
    return combined, index
  end
  Factory.tick(desktop)
  Work.tick(handlers, desktop, say)
  local o = storage.companion_work and storage.companion_work.order
  local elapsed = _G.game.tick - t.start
  if elapsed % 600 == 0 then
    log(
      "bench "
        .. phase
        .. " "
        .. (o and o.stage or "-")
        .. " "
        .. c.position.x
        .. " "
        .. api.table_to_json(inv.get_contents())
    )
  end
  if phase == "bench_start" and elapsed > 240 then
    link(desktop)
    inv.insert({ name = "iron-plate", count = 68 })
    inv.insert({ name = "copper-plate", count = 1 })
    order("craft", "iron-gear-wheel", 30)
    storage.test_phase = "bench_craft"
  elseif phase == "bench_craft" and c.crafting_queue_size > 0 then
    t.left = c.crafting_queue[1].count
    assert(order("craft", "automation-science-pack", 1) == 2)
    assert(order("craft", "transport-belt", 3) == 3)
    assert(order("craft", "transport-belt", 1) == 4)
    assert(#Work.snapshot().tasks == 4 and o.need["transport-belt"] == 4)
    assert(action(desktop, "send", "Иди ко мне"))
    assert(c.crafting_queue_size > 0 and c.crafting_queue[1].count == t.left)
    assert(Work.progress(desktop).phase == "Coming to you")
    storage.test_phase = "bench_walk"
  elseif phase == "bench_walk" then
    if c.position.x > 319 and not t.moved then
      assert(c.crafting_queue_size > 0 and c.get_item_count("iron-gear-wheel") > 0)
      assert(t.human.teleport({ 352, 110 }))
      storage.test_leader.position = t.human.position
      t.moved = true
    end
    if c.position.x >= 349 then
      assert(t.moved and c.crafting_queue_size > 0)
      log("COME_WHILE_CRAFTING_OK")
      storage.test_phase = "bench_finish"
    end
  elseif phase == "bench_finish" and not o then
    assert(
      inv.get_item_count("iron-gear-wheel") == 30
        and inv.get_item_count("transport-belt") == 4
        and inv.get_item_count("automation-science-pack") == 1
    )
    assert(inv.get_item_count("iron-plate") == 0 and inv.get_item_count("copper-plate") == 0)
    log("JOINT_CRAFT_OK")
    human.clear()
    human[1].set_stack({ name = "iron-gear-wheel", count = 98 })
    for i = 2, #human do
      human[i].set_stack({ name = "stone", count = 50 })
    end
    order("hand", "iron-gear-wheel", 5)
    storage.test_phase = "bench_full"
  elseif phase == "bench_full" and o and o.stage == "handoff" then
    assert(
      o.delivered == 2
        and human.get_item_count("iron-gear-wheel") == 100
        and inv.get_item_count("iron-gear-wheel") == 28
    )
    human[2].clear()
    storage.test_phase = "bench_given"
  elseif phase == "bench_given" and not o then
    assert(human.get_item_count("iron-gear-wheel") == 103 and inv.get_item_count("iron-gear-wheel") == 25)
    human.clear()
    t.box = assert(s.create_entity({ name = "iron-chest", position = { 320.5, 124.5 }, force = desktop.force }))
    t.box.insert({ name = "iron-plate", count = 11 })
    Factory.changed(t.box)
    order("bring", "iron-plate", 7)
    storage.test_phase = "bench_return"
  elseif phase == "bench_return" and not o then
    assert(
      human.get_item_count("iron-plate") == 7
        and t.box.get_item_count("iron-plate") == 4
        and inv.get_item_count("iron-plate") == 0,
      storage.last_report
    )
    log("HAND_AND_BRING_OK")
    assert(c.teleport({ 305, 105 }))
    inv.clear()
    inv.insert({ name = "assembling-machine-1", count = 3 })
    inv.insert({ name = "iron-gear-wheel", count = 51 })
    inv.insert({ name = "copper-plate", count = 36 })
    inv.insert({ name = "electronic-circuit", count = 19 })
    inv.insert({ name = "steel-plate", count = 6 })
    inv.insert({ name = "advanced-circuit", count = 10 })
    t.box.insert({ name = "speed-module", count = 4 })
    Factory.changed(t.box)
    order("craft", "automation-science-pack", 36)
    storage.test_phase = "bench_kit"
  elseif phase == "bench_kit" then
    if o and o.bench and o.stage == "parallel" then
      local active = 0
      for _, m in ipairs(o.bench.machines) do
        if m.entity.is_crafting() and m.entity.crafting_speed > 0.75 then
          active = active + 1
        end
      end
      if active == 3 then
        t.parallel = true
      end
    end
    if not o then
      assert(t.parallel and inv.get_item_count("automation-science-pack") == 36, storage.last_report)
      assert(inv.get_item_count("assembling-machine-2") == 3 and inv.get_item_count("speed-module") == 4)
      assert(t.box.get_item_count("speed-module") == 0 and inv.get_item_count("advanced-circuit") == 10)
      assert(s.count_entities_filtered({
        position = c.position,
        radius = 30,
        type = "assembling-machine",
        force = desktop.force,
      }) == 0)
      log("PORTABLE_SPEED_OK")
      order("kit")
      storage.test_phase = "bench_modules"
    end
  elseif phase == "bench_modules" and not o then
    assert(inv.get_item_count("speed-module") == 6 and inv.get_item_count("advanced-circuit") == 0)
    assert(inv.get_item_count("assembling-machine-2") == 3)
    log("CRAFT_MODULES_OK")
    t.chest =
      assert(s.create_entity({ name = "wooden-chest", position = { 453.5, 120.5 }, force = desktop.force }))
    assert(t.chest.insert({ name = "speed-module-2", count = 12 }) == 12)
    Factory.changed(t.chest)
    t.chest_tick = _G.game.tick
    storage.test_phase = "bench_chest"
  elseif phase == "bench_chest" and _G.game.tick - t.chest_tick > 300 then
    local lookup = Factory.lookup(desktop, { kind = "chests", item = "speed-module-2" })
    assert(lookup.total == 1 and lookup.rows[1].contents["speed-module-2"] == 12 and lookup.rows[1].eligible)
    assert(Work.supplies(desktop, { "speed-module-2" }).chests["speed-module-2"] == 12)
    order("bring", "speed-module-2", 12)
    storage.test_phase = "bench_deliver"
  elseif phase == "bench_deliver" and not o then
    assert(
      human.get_item_count("speed-module-2") == 12
        and t.chest.get_item_count("speed-module-2") == 0
        and inv.get_item_count("speed-module-2") == 0,
      storage.last_report
    )
    log("WOODEN_CHEST_MODULES_OK")
    assert(Materials.handover(desktop, c, "speed-module-2", 12) == 12)
    t.beacons = {}
    for i = 1, 7 do
      t.beacons[i] =
        assert(s.create_entity({ name = "beacon", position = { 354.5 + i * 4, 120.5 }, force = desktop.force }))
    end
    local function prepare()
      local plan, r = Work.prepare(handlers, desktop, { action = "beacon", item = "speed-module-2", count = 12 })
      assert(plan and plan.review, api.table_to_json(r))
      return plan
    end
    local plan = prepare()
    assert(not select(2, Work.begin(handlers, desktop, plan)))
    assert(t.beacons[1].get_module_inventory().insert({ name = "speed-module", count = 1 }) == 1)
    assert(not select(2, Work.begin(handlers, desktop, plan, true)))
    assert(inv.get_item_count("speed-module-2") == 12)
    local reviewed = prepare()
    Preview.show(desktop, reviewed)
    assert(select(2, Work.begin(handlers, desktop, reviewed, true)))
    storage.test_phase = "bench_beacons"
  elseif phase == "bench_beacons" and not o then
    local inserted = 0
    for _, e in ipairs(t.beacons) do
      inserted = inserted + e.get_module_inventory().get_item_count("speed-module-2")
    end
    assert(inserted == 12 and inv.get_item_count("speed-module-2") == 0, storage.last_report)
    assert(t.beacons[1].get_module_inventory().get_item_count("speed-module") == 1)
    log("BEACON_APPROVAL_OK")
    assert(c.teleport({ 305, 105 }))
    inv.insert({ name = "steel-plate", count = 6 })
    inv.insert({ name = "pipe", count = 12 })
    inv.insert({ name = "iron-gear-wheel", count = 6 })
    order("craft", "engine-unit", 6)
    storage.test_phase = "bench_engines"
  elseif phase == "bench_engines" then
    assert(c.crafting_queue_size == 0, "assembler-only item was sent to handcraft")
    if not o then
      assert(
        inv.get_item_count("engine-unit") == 6
          and inv.get_item_count("speed-module") == 6
          and inv.get_item_count("assembling-machine-2") == 3,
        storage.last_report
      )
      log("KIT_REUSE_OK")
      local recipe = desktop.force.recipes["repair-pack"]
      assert(recipe.enabled and prototypes.item["repair-pack"].type == "repair-tool")
      local can_make, result =
        Work.prepare(handlers, desktop, { action = "craft", item = "repair-pack", count = 100 })
      assert(can_make, "repair-pack x100: " .. api.table_to_json(result))
      recipe.enabled = false
      inv.clear()
      inv.insert({ name = "repair-pack", count = 3 })
      inv.insert({ name = "electronic-circuit", count = 34 })
      inv.insert({ name = "iron-gear-wheel", count = 34 })
      order("craft", "repair-pack", 100)
      storage.test_phase = "bench_locked"
    end
  elseif phase == "bench_locked" and o and o.stage == "waiting" then
    assert(o.locked == "repair-pack" and inv.get_item_count("repair-pack") == 3 and c.crafting_queue_size == 0)
    desktop.force.recipes["repair-pack"].enabled = true
    log("LOCKED_RECIPE_QUEUED_OK")
    storage.test_phase = "bench_partial"
  elseif phase == "bench_partial" then
    assert(o and o.need["repair-pack"] == 103, "dropped the repair order")
    if c.crafting_queue_size > 0 then
      t.partial = true
    elseif inv.get_item_count("repair-pack") == 20 and o.stage == "waiting" then
      assert(
        t.partial and inv.get_item_count("iron-gear-wheel") == 0 and inv.get_item_count("electronic-circuit") == 0
      )
      local task = Work.snapshot().tasks[1]
      assert(task.count == 100 and task.remaining == 83 and Work.tasks():find("83 left"))
      assert(Work.progress(desktop).title:find("17 of 100"))
      assert(c.position.x < 370, "unnecessary trip to a distant ingredient chest")
      -- A transient controller failure must not discard the paid part.
      storage.agents.main.mate_error = "supplies inaccessible"
      inv.insert({ name = "assembling-machine-2", count = 3 })
      inv.insert({ name = "speed-module", count = 6 })
      inv.insert({ name = "iron-gear-wheel", count = 166 })
      inv.insert({ name = "electronic-circuit", count = 166 })
      log("PARTIAL_17_OK")
      storage.test_phase = "bench_remainder"
    end
  elseif phase == "bench_remainder" then
    if o and o.bench then
      t.resumed = true
    end
    if not o then
      assert(t.resumed and inv.get_item_count("repair-pack") == 103, storage.last_report)
      assert(inv.get_item_count("electronic-circuit") == 0 and inv.get_item_count("iron-gear-wheel") == 0)
      log("REPAIR_PACK_100_OK")
      inv.clear()
      t.box.get_inventory(defines.inventory.chest).clear()
      assert(c.teleport({ 305, 105 }))
      t.far = assert(s.create_entity({ name = "wooden-chest", force = desktop.force, position = { 486.5, 92.5 } }))
      assert(t.far.insert({ name = "iron-gear-wheel", count = 25 }) == 25)
      Factory.changed(t.far)
      assert(inv.insert({ name = "iron-plate", count = 2 }) == 2)
      t.before = human.get_item_count("iron-gear-wheel")
      t.since = _G.game.tick
      storage.test_phase = "bench_distance"
    end
  elseif phase == "bench_distance" and _G.game.tick - t.since > 360 then
    assert(Factory.lookup(desktop, { kind = "chests", item = "iron-gear-wheel" }).total >= 1)
    local _, r = Work.prepare(handlers, desktop, { action = "bring", item = "iron-gear-wheel", count = 1 })
    assert(not next(r.pickup) and not next(r.missing), api.table_to_json(r))
    order("bring", "iron-gear-wheel", 1)
    storage.test_phase = "bench_short"
  elseif phase == "bench_short" then
    assert(c.position.x < 370)
    if not o then
      assert(
        t.far.get_item_count("iron-gear-wheel") == 25 and human.get_item_count("iron-gear-wheel") == t.before + 1
      )
      assert(inv.get_item_count("iron-plate") == 0)
      log("SHORT_HANDCRAFT_OK")
      t.near = assert(s.create_entity({ name = "iron-chest", position = { 351.5, 111.5 }, force = desktop.force }))
      assert(t.near.insert({ name = "iron-gear-wheel", count = 1 }) == 1)
      assert(inv.insert({ name = "iron-plate", count = 2 }) == 2)
      order("bring", "iron-gear-wheel", 1)
      storage.test_phase = "bench_near"
    end
  elseif phase == "bench_near" and not o then
    assert(
      t.near.get_item_count("iron-gear-wheel") == 0 and human.get_item_count("iron-gear-wheel") == t.before + 2
    )
    assert(inv.get_item_count("iron-plate") == 2)
    log("SHORT_PICKUP_OK")
    assert(c.teleport({ 305, 105 }))
    t.idle = assert(s.create_entity({
      name = "assembling-machine-3",
      recipe = "automation-science-pack",
      force = desktop.force,
      position = { 305.5, 100.5 },
    }))
    Factory.changed(t.idle)
    inv.clear()
    inv.insert({ name = "iron-gear-wheel", count = 8 })
    inv.insert({ name = "copper-plate", count = 8 })
    t.since = _G.game.tick
    storage.test_phase = "bench_power"
  elseif phase == "bench_power" and _G.game.tick - t.since > 460 then
    assert(t.idle.energy > 0 and c.teleport({ 305, 105 }))
    local check, r =
      Work.prepare(handlers, desktop, { action = "craft", item = "automation-science-pack", count = 8 })
    assert(
      check and r.manufacture and r.manufacture["automation-science-pack"] == 8,
      api.table_to_json({
        result = r,
        hand = c.crafting_speed,
        station = t.idle.crafting_speed,
        producers = #Factory.producers(desktop, "automation-science-pack"),
      })
    )
    order("craft", "automation-science-pack", 8)
    storage.test_phase = "bench_configured"
  elseif phase == "bench_configured" then
    assert(c.crafting_queue_size == 0, "Handcrafted despite a faster assembler")
    if not o then
      assert(
        inv.get_item_count("automation-science-pack") == 8 and t.idle.products_finished == 8,
        storage.last_report
      )
      log("FAST_CONFIGURED_OK")
      inv.clear()
      -- No assemblers, circuits, gears or pipes in the backpack. Just enough
      -- raw stock for one assembler and one assembler-only engine.
      assert(inv.insert({ name = "iron-plate", count = 26 }) == 26)
      assert(inv.insert({ name = "copper-plate", count = 5 }) == 5)
      assert(inv.insert({ name = "steel-plate", count = 1 }) == 1)
      order("craft", "engine-unit", 1)
      storage.test_phase = "bench_bootstrap"
    end
  elseif phase == "bench_bootstrap" then
    assert(c.position.x < 370, "Travelled to distant parts for a cheap intermediate")
    if c.crafting_queue_size > 0 and c.crafting_queue[1].recipe == "assembling-machine-1" then
      t.made_machine = true
    end
    if o and o.bench and o.stage == "parallel" then
      assert(#o.bench.machines == 1)
      local e = o.bench.machines[1].entity
      if e.is_crafting() and e.get_recipe().name == "engine-unit" then
        t.made_engine = true
      end
    end
    if not o then
      assert(t.made_machine and t.made_engine and inv.get_item_count("engine-unit") == 1, storage.last_report)
      assert(inv.get_item_count("assembling-machine-1") == 1 and t.far.get_item_count("iron-gear-wheel") == 25)
      assert(t.idle.valid and t.idle.get_recipe().name == "automation-science-pack")
      log("BOOTSTRAP_ASSEMBLER_OK")
      storage.test_phase = "done"
    end
  end
end
