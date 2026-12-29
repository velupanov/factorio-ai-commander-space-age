local function test_blueprints(s, c, phase, call)
  local t = storage.stock_test
  local function request(op, x, y, draft)
    action(desktop, "send", "blueprint " .. op)
    assert(call("poll").event.question)
    local r = call("propose", { action = "blueprint", op = op, x = x, y = y, draft = draft })
    call("reply", { message = "Blueprint test" })
    return r
  end
  if t.stack.valid then
    desktop.cursor_stack = t.stack[1]
  end
  desktop.is_cursor_blueprint = function()
    return true
  end
  local function ghost(name, x, y)
    return assert(
      s.create_entity({ name = "entity-ghost", inner_name = name, position = { x, y }, force = desktop.force })
    )
  end
  if phase == "stock_bp" then
    local bp = t.stack[1]
    desktop.force.recipes["steel-chest"].enabled = true
    local source = bp.export_stack()
    local info = call("blueprint_inspect", {})
    assert(info.total == 2 and #info.rows == 2 and not info.label, api.table_to_json(info))
    local id = info.rows[1].name == "iron-chest" and info.rows[1].id or info.rows[2].id
    assert(call("blueprint_preview", { edits = { { id = id, replace = "roboport" } } }).error == "draft_edit")
    local a = call("blueprint_preview", {
      x = 180,
      y = 140,
      edits = {
        { id = id, replace = "steel-chest", dx = -1 },
        { add = "transport-belt", x = 0.5, y = -1.5, direction = 4 },
      },
    })
    assert(a.draft and a.total == 3 and a.need["steel-chest"] == 1 and a.changed == 2, api.table_to_json(a))
    local b = call("blueprint_preview", { draft = a.draft, edits = { { id = id, replace = "iron-chest" } } })
    assert(b.draft and b.draft ~= a.draft and b.need["iron-chest"] == 1, api.table_to_json(b))
    assert(bp.export_stack() == source)
    local mark = request("mark", nil, nil, a.draft)
    assert(mark.marked == 3 and mark.x == 180, api.table_to_json(mark))
    local made = {}
    for _, g in pairs(s.find_entities_filtered({ position = { 180, 140 }, radius = 6, type = "entity-ghost" })) do
      made[g.ghost_name] = true
      g.destroy()
    end
    assert(made["steel-chest"] and made["transport-belt"] and made["wooden-chest"])
    assert(bp.export_stack() == source)
    local moved = call("blueprint_preview", { x = 207, y = 128, relocate = true })
    assert(moved.draft and moved.tried > 1, api.table_to_json(moved))
    bp.label = "changed"
    assert(request("mark", nil, nil, b.draft).error == "draft_changed")
    desktop.force.recipes["fast-transport-belt"].enabled = true
    desktop.force.recipes["assembling-machine-2"].enabled = true
    bp.set_blueprint_entities({
      {
        entity_number = 1,
        name = "assembling-machine-1",
        position = { x = -1.5, y = 0.5 },
        recipe = "iron-gear-wheel",
        tags = { private = "local" },
      },
      { entity_number = 2, name = "transport-belt", position = { x = 1.5, y = 0.5 }, direction = 4 },
    })
    local upgraded = call(
      "blueprint_preview",
      { profile = "upgrade", x = 180, y = 140, edits = { { id = 1, recipe = "copper-cable" } } }
    )
    assert(
      upgraded.changed == 2 and not upgraded.need["transport-belt"] and not upgraded.need["assembling-machine-1"],
      api.table_to_json(upgraded)
    )
    assert(not api.table_to_json(upgraded):find("private"))
    assert(upgraded.saved["transport-belt"] == 1 and upgraded.open_belts == 1)
    local stripped = call("blueprint_preview", { draft = upgraded.draft, edits = { { id = 2, omit = true } } })
    assert(stripped.draft and stripped.total == 1 and stripped.open_belts == 0, api.table_to_json(stripped))
    local connected = call("blueprint_preview", {
      draft = stripped.draft,
      edits = {
        { add = "inserter", x = 0.5, y = 0.5, direction = 4 },
        {
          add = "iron-chest",
          x = 1.5,
          y = 0.5,
        },
      },
    })
    assert(
      connected.draft
        and connected.open_arms == 0
        and connected.rows[2].drop == 1
        and connected.rows[2].pickup == 3,
      api.table_to_json(connected)
    )
    local budget = call("blueprint_preview", { profile = "economy", draft = upgraded.draft })
    assert(
      budget.need and budget.need["transport-belt"] and budget.need["assembling-machine-1"],
      api.table_to_json(budget)
    )
    assert(request("mark", nil, nil, upgraded.draft).marked == 2)
    local recipe
    for _, g in pairs(s.find_entities_filtered({ position = { 180, 140 }, radius = 6, type = "entity-ghost" })) do
      if g.ghost_type == "assembling-machine" then
        recipe = g.get_recipe().name
        assert(g.tags.private == "local")
      end
      g.destroy()
    end
    assert(recipe == "copper-cable")
    assert(bp.import_stack(source) == 0)
    log("BLUEPRINT_REVISION_OK")
    local r = request("build", 207, 128)
    assert(r.error == "conflict" and t.first.valid and not t.first.to_be_deconstructed(), api.table_to_json(r))
    local m = request("mark", 165, 126)
    assert(m.started and m.marked == 2 and #storage.companion_blueprints.queue == 0, api.table_to_json(m))
    local b = request("build", 148, 126)
    assert(b.started and b.targets == 2 and not pending and b.need["iron-chest"] == 1, api.table_to_json(b))
    local q = storage.companion_blueprints.queue[1]
    local other = q.rows[1].item == "iron-chest" and q.rows[2] or q.rows[1]
    assert(other.ghost.revive())
    t.first.insert({ name = "iron-plate", count = 8 })
    Factory.changed(t.first)
    local e = { tick = _G.game.tick, player_index = 1, position = { x = 152, y = 138 } }
    M.before_build(e)
    e.entity = ghost("wooden-chest", 152.5, 138.5)
    M.player_built(e)
    M.player_built(e)
    e.entity = ghost("steel-chest", 153.5, 138.5)
    M.player_built(e)
    e.entity.destroy()
    assert(#storage.companion_blueprints.queue == 2 and storage.companion_blueprints.queue[2].total == 2)
    c.insert({ name = "wooden-chest", count = 1 })
    t.project = q
    t.other = storage.companion_blueprints.queue[2]
    storage.test_phase = "stock_shared"
    log("BLUEPRINT_MARK_OK")
  elseif phase == "stock_shared" then
    local o = storage.companion_work.order
    if o then
      if o.stage == "crafting" then
        t.crafted = true
      end
      assert(not pending and o.stage ~= "waiting", storage.last_report)
    end
    if #storage.companion_blueprints.queue > 0 then
      return
    end
    assert(t.crafted and t.first.get_item_count("iron-plate") == 0 and t.project.built == 2)
    assert(s.find_entity("wooden-chest", { 152.5, 138.5 }) and not s.find_entity("steel-chest", { 153.5, 138.5 }))
    assert(t.other.built == 1 and t.other.skipped == 1 and c.get_item_count("wooden-chest") == 0)
    assert(s.count_entities_filtered({ position = { 165, 126 }, radius = 5, type = "entity-ghost" }) == 2)
    assert(request("help", 165, 126).targets == 2)
    action(desktop, "stop")
    assert(#storage.companion_blueprints.queue == 0)
    assert(request("off").auto == false)
    M.player_built({ player_index = 1, tick = _G.game.tick, entity = ghost("iron-chest", 155.5, 140.5) })
    assert(#storage.companion_blueprints.queue == 0)
    local live = call("ghost_search", { x = 155.5, y = 140.5, radius = 2 })
    assert(live.total == 1 and live.tracked == 0 and live.by_name["iron-chest"] == 1)
    assert(request("on").auto)
    desktop.is_cursor_blueprint = function()
      return false
    end
    local manual = ghost("wooden-chest", 156.5, 140.5)
    M.player_built({ player_index = 1, tick = _G.game.tick, entity = manual })
    local added = call("ghost_search", { x = 155.5, y = 140.5, radius = 2 })
    assert(added.total == 2 and added.tracked == 1 and #storage.companion_blueprints.queue == 1)
    local adopt = request("help_all")
    assert(adopt.targets >= 3 and adopt.tracked == 1)
    local repeat_request = request("help_all")
    assert(repeat_request.targets == 0 and repeat_request.tracked == adopt.targets + 1)
    log("MANUAL_GHOST_OK")
    t.stack.destroy()
    desktop.cursor_stack = nil
    log("BLUEPRINT_SHARED_OK")
    action(desktop, "stop")
    -- Keep the parallel fetch case, with a genuinely faster machine on
    -- the return trip. A remote level-one assembler loses to handcrafting.
    assert(t.producer.destroy())
    t.producer = assert(s.create_entity({
      name = "assembling-machine-3",
      recipe = "iron-gear-wheel",
      position = { 222.5, 134.5 },
      force = desktop.force,
    }))
    Factory.changed(t.producer)
    t.second.insert({ name = "iron-plate", count = 40 })
    Factory.changed(t.second)
    t.start = _G.game.tick
    storage.test_phase = "stock_prep_queue"
  elseif phase == "stock_prep_queue" and _G.game.tick - t.start > 300 then
    action(desktop, "send", "Make gears, fetch two batches and collect steel")
    assert(call("poll").event.question)
    local list = call("propose_tasks", {
      orders = {
        { action = "craft", item = "iron-gear-wheel", count = 20 },
        { action = "fetch", item = "stone-brick", count = 2 },
        { action = "fetch", item = "stone-brick", count = 3 },
        { action = "fetch", item = "steel-plate", count = 1 },
      },
    })
    assert(
      list.results[1].started and list.results[2].queued == 1 and list.results[4].queued == 3 and not pending,
      api.table_to_json(list)
    )
    assert(call("propose_tasks", { orders = { { action = "stop" } } }).error == "no_request")
    assert(#Work.snapshot().tasks == 4 and Work.tasks():find("steel%-plate"))
    call("reply", { message = "Four jobs." })
    storage.test_phase = "stock_queue"
  elseif phase == "stock_queue" then
    local work = storage.companion_work
    local o = work.order
    assert(c.crafting_queue_size == 0, "handcrafted instead of using the faster machine on the route")
    if o and o.action == "fetch" and t.producer.is_crafting() then
      t.parallel = true
    end
    if not o or o.item ~= "steel-plate" or o.stage ~= "waiting" or #work.queue > 0 then
      return
    end
    assert(
      t.parallel
        and t.producer.get_recipe().name == "iron-gear-wheel"
        and t.producer.products_finished == 20
        and c.get_item_count("iron-gear-wheel") == 23
    )
    assert(c.get_item_count("stone-brick") == 5 and t.second.get_item_count("stone-brick") == 2)
    log("PARALLEL_QUEUE_OK")
    action(desktop, "stop")
    assert(#Work.snapshot().tasks == 0)
    for x = 240, 1380, 80 do
      s.request_to_generate_chunks({ x, 128 }, 2)
    end
    s.force_generate_chunk_requests()
    for _, v in pairs(s.find_entities_filtered({ area = { { 260, 120 }, { 1360, 135 } } })) do
      if v.type ~= "character" then
        v.destroy()
      end
    end
    local tiles = {}
    for x = 255, 1360 do
      for y = 121, 134 do
        tiles[#tiles + 1] = { name = "grass-1", position = { x, y } }
      end
    end
    s.set_tiles(tiles)
    t.far = assert(s.create_entity({ name = "iron-chest", force = desktop.force, position = { 1340.5, 128.5 } }))
    t.far.insert({ name = "steel-plate", count = 2 })
    Factory.changed(t.far)
    t.start = _G.game.tick
    storage.test_phase = "stock_far"
  elseif phase == "stock_far" and _G.game.tick - t.start > 220 then
    action(desktop, "send", "fetch steel-plate 2")
    assert(call("poll").event.question)
    local r = call("propose", { action = "fetch", item = "steel-plate", count = 2 })
    assert(r.started and not pending and r.remote["steel-plate"].x == 1340.5, api.table_to_json(r))
    call("reply", { message = "Long trip." })
    storage.test_phase = "stock_unbounded"
  elseif phase == "stock_unbounded" then
    local task = storage.agents.main.task
    if task and task.kind == "mate_pickup" then
      task.deadline = 1 -- even a restored pre-upgrade pickup must not time out
      if c.position.x > 1300 then
        t.walked = true
      end
    end
    if storage.companion_work.order then
      return
    end
    assert(
      t.walked and c.get_item_count("steel-plate") == 2 and t.far.get_item_count("steel-plate") == 0,
      storage.last_report
    )
    log("UNBOUNDED_PICKUP_OK")
    storage.test_phase = "begin_rail"
  end
end
