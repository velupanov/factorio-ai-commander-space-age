local function test_circuits(s, c, phase, say)
  local t = storage.freight
  local elapsed = _G.game.tick - t.start
  desktop.position = storage.test_leader.position
  desktop.cursor_stack = t.cursor[1]
  local sid = string.rep("d", 32)
  local function call(cmd, args)
    return dispatch(handlers, desktop, { cmd = cmd, args = args, session = sid }, sid, 45678)
  end
  local function order(a)
    action(desktop, "send", "test circuit")
    local e = call("poll").event
    if e.alert then
      e = call("poll").event
    end
    assert(e.question)
    local result = call("propose", a)
    call("reply", { message = "Test" })
    return result
  end
  local function supply(r)
    for k, n in pairs(r.need) do
      assert(c.insert({ name = k, count = n }) == n, k)
    end
  end
  local function signal()
    return t.lamp.get_signal({ type = "virtual", name = "signal-Z" }, 1, 2)
  end
  local function no_ghosts()
    assert(s.count_entities_filtered({ area = { { 260, 50 }, { 500, 288 } }, type = "entity-ghost" }) == 0)
  end
  if t.direct then
    no_ghosts()
  end
  Factory.tick(desktop)
  Work.tick(handlers, desktop, say)
  local o = storage.companion_work and storage.companion_work.order
  if elapsed > 10000 then
    error(phase .. " stalled " .. tostring(storage.last_report))
  end
  if phase == "signals_start" and elapsed > 240 then
    link(desktop)
    call("poll")
    local bp = t.cursor[1]
    bp.set_stack({ name = "blueprint" })
    local entities = {}
    for i = 0, 1023 do
      entities[i + 1] = {
        entity_number = i + 1,
        name = "transport-belt",
        position = { x = i % 32 - 15.5, y = math.floor(i / 32) - 15.5 },
      }
    end
    bp.set_blueprint_entities(entities)
    local page = call("blueprint_inspect", { offset = 1000 })
    assert(page.total == 1024 and #page.rows == 24 and not page.next_offset, api.table_to_json(page):sub(1, 110))
    local draft =
      call("blueprint_preview", { x = 390, y = 178, edits = { { id = page.rows[1].id, direction = 4 } } })
    assert(
      draft.draft and draft.total == 1024 and draft.need["transport-belt"] == 1024,
      api.table_to_json(draft):sub(1, 110)
    )
    local r = order({ action = "blueprint", op = "build", draft = draft.draft })
    assert(r.targets == 1024 and r.queued == 4, api.table_to_json(r))
    Work.stop(desktop)
    for _, g in pairs(s.find_entities_filtered({ area = { { 340, 120 }, { 450, 235 } }, type = "entity-ghost" })) do
      g.destroy()
    end
    bp.clear()
    -- A new repeated design crossing the Windows UDP packet size, with
    -- independent wires in every copy. No partial project may be visible.
    local large = { blank = true, edits = {}, wires = {}, x = 390, y = 178 }
    for i = 0, 511 do
      local x, y = (i % 32) * 2 - 31.5, math.floor(i / 32) - 7.5
      large.edits[#large.edits + 1] = { add = "constant-combinator", x = x, y = y }
      large.edits[#large.edits + 1] = { add = "small-lamp", x = x + 1, y = y }
      large.wires[#large.wires + 1] = { from = i * 2 + 1, to = i * 2 + 2, color = "green" }
    end
    local text = api.table_to_json(large)
    assert(#text > 48000)
    local result
    for start = 1, #text, 7800 do
      local final = start + 7800 > #text
      local index = 1 + (start - 1) / 7800
      result = call(
        "layout_part",
        { kind = "blueprint_preview", message = text:sub(start, start + 7799), index = index, final = final }
      )
      if not final then
        assert(result.received == index and not result.draft)
      end
    end
    assert(result.total == 1024 and result.wire_count == 512, api.table_to_json(result):sub(1, 160))
    local tail = call("blueprint_inspect", { draft = result.draft, wire_offset = 500, offset = 1000 })
    assert(#tail.wires == 12 and #tail.rows == 24)
    local bulk = order({ action = "blueprint", op = "direct", draft = result.draft })
    assert(bulk.targets == 1024 and bulk.queued == 4, api.table_to_json(bulk))
    no_ghosts()
    Work.stop(desktop)
    log("LARGE_BLUEPRINT_OK")
    local catalog = call("blueprint_parts", { query = "turret" })
    local names = {}
    for _, row in ipairs(catalog.rows) do
      names[row.name] = row.direct
    end
    assert(names["laser-turret"] and names["flamethrower-turret"], api.table_to_json(catalog))
    local plan = {
      blank = true,
      x = 300,
      y = 105,
      rotation = 0,
      edits = {
        {
          add = "constant-combinator",
          key = "in",
          x = -3.5,
          y = 0.5,
          logic = { kind = "constant", signals = { { signal = "signal-X", count = 8 } } },
        },
        {
          add = "arithmetic-combinator",
          key = "mul",
          x = -2,
          y = 0.5,
          direction = 4,
          logic = {
            kind = "arithmetic",
            left = "signal-X",
            op = "*",
            right = 3,
            out = "signal-Y",
            left_net = "red",
          },
        },
        {
          add = "decider-combinator",
          key = "cmp",
          x = 1,
          y = 0.5,
          direction = 4,
          logic = {
            kind = "decider",
            conditions = { { left = "signal-Y", op = ">", right = 30 } },
            outputs = { { signal = "signal-Z", count = 7 } },
          },
        },
        {
          add = "small-lamp",
          key = "lamp",
          x = 3.5,
          y = 0.5,
          logic = {
            kind = "gate",
            left = "signal-Z",
            op = ">",
            right = 0,
          },
        },
        {
          add = "selector-combinator",
          key = "sel",
          x = 0,
          y = 2.5,
          direction = 4,
          logic = {
            kind = "selector",
            op = "select",
            index = 0,
          },
        },
      },
      wires = {
        { from = "in", to = "mul", color = "red" },
        { from = "mul", to = "cmp", color = "red" },
        { from = "cmp", to = "lamp", color = "red" },
        { from = "in", to = "sel", color = "green" },
      },
    }
    local v = call("blueprint_preview", plan)
    assert(v.draft and v.custom and v.wire_count == 4, api.table_to_json(v):sub(1, 180))
    local bad = call("blueprint_preview", { draft = v.draft, edits = { { id = 2, dx = 30 } } })
    assert(bad.error == "circuit_reach", api.table_to_json(bad))
    local logic = {
      kind = "decider",
      conditions = {
        { left = "signal-Y", op = ">", right = 20 },
        { left = "signal-Y", op = "<=", right = 24, join = "and" },
      },
      outputs = { { signal = "signal-Z", count = 7 } },
    }
    local v2 = call("blueprint_preview", {
      draft = v.draft,
      edits = { { id = 3, logic = logic } },
      wires = { { from = 3, to = 4, color = "red", remove = true }, { from = 3, to = 4, color = "green" } },
    })
    assert(v2.draft and v2.wires_added == 1 and v2.wires_removed == 1, api.table_to_json(v2):sub(1, 150))
    local save = order({ action = "blueprint", op = "save", draft = v2.draft })
    assert(save.copied and bp.is_blueprint_setup(), api.table_to_json(save))
    local check = call("blueprint_inspect", { circuit_only = true })
    assert(check.circuit_count == 5 and check.wire_count == 4, api.table_to_json(check))
    assert(order({ action = "blueprint", op = "save", draft = v2.draft }).error == "cursor_busy")
    bp.clear()
    no_ghosts()
    local moved = call("blueprint_preview", {
      draft = v2.draft,
      x = 365,
      y = 125,
      edits = { { id = 5, dx = 1 } },
      wires = { { from = 3, to = 3, color = "red" } },
    })
    assert(moved.draft and moved.wire_count == 5, api.table_to_json(moved):sub(1, 140))
    local marked = order({ action = "blueprint", op = "mark", draft = moved.draft })
    assert(marked.marked == 5, api.table_to_json(marked))
    for _, g in pairs(s.find_entities_filtered({ position = { 365, 125 }, radius = 15, type = "entity-ghost" })) do
      g.destroy()
    end
    no_ghosts()
    log("CUSTOM_DESIGN_OK")
    supply(v2)
    t.direct = true
    local build = order({ action = "blueprint", op = "direct", draft = v2.draft })
    assert(build.started and build.targets == 5, api.table_to_json(build))
    storage.test_phase = "signals_built"
  elseif phase == "signals_built" and not o and #storage.companion_blueprints.queue == 0 then
    t.lamp = assert(s.find_entity("small-lamp", { 303.5, 105.5 }), storage.last_report)
    t.start = _G.game.tick
    storage.test_phase = "signals_verify"
  elseif phase == "signals_verify" and elapsed > 100 then
    local scan = call("circuit_scan", { x = 300, y = 105, radius = 4, connected = true })
    assert(#scan.wires == 4 and signal() == 7, api.table_to_json(scan))
    log("DIRECT_WIRING_OK")
    local ids = {}
    for _, e in ipairs(scan.rows) do
      ids[e.name] = e.id
    end
    local a = {
      action = "circuit",
      edits = {
        {
          id = ids["constant-combinator"],
          logic = {
            kind = "constant",
            signals = { { signal = "signal-X", count = 3 } },
          },
        },
      },
      wires = {
        { from = ids["decider-combinator"], to = t.lamp.unit_number, color = "green", remove = true },
        { from = ids["decider-combinator"], to = t.lamp.unit_number, color = "red" },
      },
    }
    local preview = call("circuit_preview", a)
    assert(call("circuit_preview", {
      action = "circuit",
      wires = {
        { from = ids["constant-combinator"], to = ids["arithmetic-combinator"], color = "red" },
      },
    }).error == "circuit_wire")
    assert(call("circuit_preview", {
      action = "circuit",
      edits = {
        {
          id = ids["arithmetic-combinator"],
          logic = { kind = "arithmetic", op = "+", left = "not-a-signal", right = 1, out = "signal-A" },
        },
      },
    }).error == "circuit_logic")
    assert(preview.requires_review and not pending, api.table_to_json(preview))
    assert(order(a).approval and pending and signal() == 7)
    local src = assert(s.find_entity("constant-combinator", { 296.5, 105.5 })).get_control_behavior()
    src.enabled = false
    action(desktop, "approve")
    assert(not storage.companion_work.order and not src.enabled)
    src.enabled = true
    assert(order(a).approval and pending)
    action(desktop, "approve")
    assert(storage.companion_work.order)
    t.start = _G.game.tick
    storage.test_phase = "signals_changed"
  elseif phase == "signals_changed" and not o and elapsed > 300 then
    local scan = call("circuit_scan", { x = 300, y = 105, radius = 4, connected = true })
    assert(
      signal() == 0 and #scan.wires == 4 and t.lamp.get_wire_connector(1, false).connection_count == 1,
      api.table_to_json(scan)
    )
    log("LIVE_CIRCUIT_OK")
    local edits = { { add = "laser-turret", x = 0, y = 0 }, { add = "flamethrower-turret", x = 3, y = 0.5 } }
    local preview = call("blueprint_preview", { blank = true, edits = edits, x = 317, y = 105 })
    assert(preview.draft, api.table_to_json(preview))
    supply(preview)
    local result = order({ action = "blueprint", op = "direct", connect = false, edits = edits, x = 317, y = 105 })
    assert(result.started and result.direct, api.table_to_json(result))
    storage.test_phase = "signals_defense"
  elseif phase == "signals_defense" and not o and #storage.companion_blueprints.queue == 0 then
    assert(
      s.find_entity("laser-turret", { 317, 105 }) and s.find_entity("flamethrower-turret", { 320, 105.5 }),
      storage.last_report
    )
    assert(not desktop.cursor_stack.valid_for_read)
    assert(order({
      action = "blueprint",
      op = "direct",
      edits = { { add = "laser-turret", x = 0, y = 0 } },
      x = 317,
      y = 105,
    }).error == "draft_site")
    no_ghosts()
    assert(c.get_item_count("laser-turret") == 0 and c.get_item_count("flamethrower-turret") == 0)
    local more = order({
      action = "blueprint",
      op = "direct",
      edits = {
        { add = "assembling-machine-2", x = 0.5, y = 0.5, recipe = "iron-gear-wheel" },
        { add = "transport-belt", x = 2.5, y = 0.5, direction = 4, logic = { kind = "gate", read = "hold" } },
        { add = "wooden-chest", x = 3.5, y = 0.5 },
      },
      wires = { { from = 2, to = 3, color = "green" } },
    })
    assert(more.started and more.direct, api.table_to_json(more))
    t.more = more
    supply(more)
    storage.test_phase = "signals_extra"
  elseif phase == "signals_extra" and not o and #storage.companion_blueprints.queue == 0 then
    local area = { { 260, 50 }, { 500, 288 } }
    local machine =
      assert(s.find_entities_filtered({ name = "assembling-machine-2", area = area })[1], storage.last_report)
    assert(machine.get_recipe().name == "iron-gear-wheel")
    local belt = assert(s.find_entities_filtered({ name = "transport-belt", area = area })[1])
    assert(belt.get_control_behavior().read_contents and belt.get_wire_connector(2, false).connection_count == 1)
    no_ghosts()
    local rules = {
      { kind = "selector", op = "select", index = 0, compare = ">=", max = false },
      { kind = "selector", op = "time", out = "signal-T", day = "signal-A", length = "signal-B" },
      { kind = "selector", op = "stack-size" },
      { kind = "selector", op = "count", out = "signal-N" },
      { kind = "selector", op = "random", interval = 60 },
    }
    if real_script.active_mods.quality then
      rules[#rules + 1] = { kind = "selector", op = "quality-filter", quality = "rare", compare = ">=" }
      rules[#rules + 1] = { kind = "selector", op = "quality-transfer", quality = "rare", out = "iron-plate" }
      rules[#rules + 1] = { kind = "selector", op = "quality-transfer", left = "copper-plate", out = "iron-plate" }
      rules[#rules + 1] = { kind = "selector", op = "quality-select", max = true }
    end
    local selectors = {}
    for i, rule in ipairs(rules) do
      selectors[i] = { add = "selector-combinator", x = i * 2 + 0.5, y = 0, logic = rule }
    end
    local bp = call("blueprint_preview", { blank = true, edits = selectors, x = 391, y = 170, rotation = 0 })
    assert(bp.draft, api.table_to_json(bp))
    assert(order({ action = "blueprint", op = "save", draft = bp.draft }).copied)
    local after = call("blueprint_inspect", {})
    local ops = {}
    for _, v in ipairs(after.rows) do
      ops[v.logic.op] = true
    end
    for _, v in ipairs(rules) do
      assert(ops[v.op], api.table_to_json(after))
    end
    log("DIRECT_TURRETS_OK")
    storage.test_phase = "done"
  end
end
