local function robot_start(s, c, index)
  freight_start(s, c)
  local t = storage.freight
  local function make(name, x, y)
    return assert(s.create_entity({ name = name, force = desktop.force, position = { x, y } }), name)
  end
  t.case = index or 1
  if t.case == 6 then
    desktop.force.recipes["requester-chest"].enabled = false
  end
  t.port = make("roboport", 309, 100)
  t.port.energy = 100000000
  if t.case == 5 then
    t.cold = make("roboport", 337, 80)
  end
  t.gun = make("gun-turret", 366, 103)
  t.wall = make("stone-wall", 362.5, 102.5)
  t.wall.health = t.wall.health - 60
  t.chest = make("requester-chest", 314.5, 99.5)
  t.feed = make("passive-provider-chest", 316.5, 99.5)
  for _, k in ipairs({
    "flying-robot-frame",
    "electronic-circuit",
    "advanced-circuit",
    "steel-plate",
    "electric-engine-unit",
    "battery",
  }) do
    t.feed.insert({ name = k, count = 45 })
  end
  t.orders = {
    { op = "extend", item = "iron-ore" },
    { op = "cover", x = 350, y = 112, radius = 38 },
    { op = "defend", x = 315, y = 114, radius = 80 },
    { op = "fleet", construction = 3, logistic = 4, x = 318, y = 119 },
    { op = "optimize", x = 337, y = 80, radius = 8 },
    { op = "fleet", construction = 3, logistic = 4, x = 318, y = 119 },
  }
  storage.test_phase = "robonet_prepare"
end
local function test_robots(s, c, phase, say)
  local t = storage.freight
  local elapsed = _G.game.tick - t.start
  desktop.position = storage.test_leader.position
  local sid = string.rep("d", 32)
  local function call(cmd, args)
    return dispatch(handlers, desktop, { cmd = cmd, args = args, session = sid }, sid, 45678)
  end
  local function request(info, layout)
    action(desktop, "send", "network")
    local e = call("poll").event
    if e.alert then
      e = call("poll").event
    end
    assert(e.question)
    local result = call("propose", { action = "network", id = info.id, layout = layout })
    call("reply", { message = "Test" })
    return result
  end
  Factory.tick(desktop)
  Work.tick(handlers, desktop, say)
  local o = storage.companion_work and storage.companion_work.order
  if phase == "robonet_wait" and elapsed > 40000 then
    error("Robot case stalled " .. t.case .. " " .. storage.last_report)
  end
  if phase == "robonet_prepare" and elapsed > 240 then
    link(desktop)
    call("poll")
    local stats = call("robot_survey", { op = "status" })
    assert(stats.ports >= 1 and stats.networks >= 1, api.table_to_json(stats))
    local plans = api.json_to_table([==[@@ROBOT_PLANS@@]==])
    if not plans[1] then
      for i, a in ipairs(t.orders) do
        if i == 5 then
          t.cold = assert(s.create_entity({ name = "roboport", position = { 337, 80 }, force = desktop.force }))
        end
        if i == 6 then
          desktop.force.recipes["requester-chest"].enabled = false
          t.cold.destroy()
        end
        local response = call("robot_survey", a)
        assert(response.terrain, api.table_to_json(response))
        local data = api.table_to_json(response.terrain)
        for k = 1, #data, 3200 do
          log("GEOMETRY" .. i .. "=" .. data:sub(k, k + 3199))
        end
      end
      log("SURVEYS_OK")
      storage.test_phase = "done"
      return
    end
    if t.case == 1 then
      local function edit()
        local scan = call("robot_survey", { op = "request", item = "iron-plate", count = 45, x = 314.5, y = 99.5 })
        local review = request(scan, {})
        assert(review.approval and pending, api.table_to_json(review))
      end
      edit()
      assert(B.apply_logistic_requests(t.chest, { ["copper-plate"] = 2 }, false, "normal"))
      action(desktop, "approve")
      assert(not (storage.companion_work and storage.companion_work.order))
      edit()
      action(desktop, "approve")
      storage.test_phase = "robonet_edited"
    else
      storage.test_phase = "robonet_begin"
    end
  elseif phase == "robonet_edited" and not o then
    local sec = t.chest.get_logistic_sections()
    assert(
      sec.sections_count >= 2
        and sec.get_section(1).get_slot(1).min == 2
        and sec.get_section(2).get_slot(1).min == 45,
      storage.last_report
    )
    log("REQUEST_REVIEW_OK")
    local scan = call("robot_survey", { op = "load", logistic = 2, construction = 1 })
    c.insert({ name = "construction-robot", count = 1 })
    c.insert({ name = "logistic-robot", count = 2 })
    assert(request(scan, {}).approval)
    action(desktop, "approve")
    storage.test_phase = "robonet_loaded"
  elseif phase == "robonet_loaded" and not o then
    if t.port.logistic_cell.logistic_network.all_logistic_robots < 2 then
      return
    end
    assert(t.port.logistic_cell.logistic_network.all_construction_robots == 1)
    log("PORT_LOAD_OK")
    storage.test_phase = "robonet_begin"
  elseif phase == "robonet_begin" then
    local plans = api.json_to_table([==[@@ROBOT_PLANS@@]==])
    local i = t.case
    local info = call("robot_survey", t.orders[i])
    assert(info.id, api.table_to_json(info))
    if i == 1 then
      local bad =
        call("robot_preview", { action = "network", id = info.id, layout = { { "roboport", 309, 100 } } })
      assert(bad.error == "robot_retry" and #bad.blocked == 1)
    end
    local plan = call("robot_preview", { action = "network", id = info.id, layout = plans[i] })
    assert(plan.need and plan.placements > 0, api.table_to_json(plan))
    for k, n in pairs(plan.need) do
      assert(c.insert({ name = k, count = n }) == n, k)
    end
    info = call("robot_survey", t.orders[i])
    local r = request(info, plans[i])
    if i == 3 or i == 5 then
      assert(r.approval and pending, api.table_to_json(r))
      action(desktop, "approve")
    else
      assert(r.started and not pending, api.table_to_json(r))
    end
    t.work = assert(storage.companion_work.order.robot)
    storage.test_phase = "robonet_wait"
  elseif phase == "robonet_wait" then
    if elapsed % 600 == 0 then
      log(
        "Robot case "
          .. t.case
          .. " step "
          .. t.work.index
          .. " "
          .. (o and o.stage or "-")
          .. " "
          .. (storage.last_report or "")
      )
    end
    if o then
      return
    end
    local net = t.port.logistic_cell.logistic_network
    if t.case == 1 then
      assert(storage.last_report:find("Verified robot"), storage.last_report)
      local q = t.work.goals[1]
      assert(s.find_logistic_network_by_position(q, desktop.force) == net)
      log("ORE_CHAIN_OK")
    elseif t.case == 2 then
      assert(storage.last_report:find("Verified robot"), storage.last_report)
      for _, q in ipairs(t.work.goals) do
        assert(s.find_logistic_network_by_position(q, desktop.force) == net)
      end
      log("GRID_COVERAGE_OK")
    elseif t.case == 3 then
      assert(storage.last_report:find("Verified robot"), storage.last_report)
      if t.gun.get_item_count("firearm-magazine") == 0 or t.wall.health < t.wall.max_health then
        return
      end
      log("AUTOMATIC_DEFENSE_SUPPLY_OK")
    elseif t.case == 6 then
      if net.all_logistic_robots < 4 or net.all_construction_robots < 3 then
        return
      end
      assert(
        t.feed.get_item_count("flying-robot-frame") == 40,
        "Expected exactly five extra frames, left " .. t.feed.get_item_count("flying-robot-frame")
      )
      assert(t.feed.get_item_count("advanced-circuit") == 39)
      assert(t.feed.get_item_count("electronic-circuit") == 41)
      assert(not t.work.factory.requests)
      log("EARLY_ROBOT_DELIVERY_OK")
      assert(call("robot_survey", { op = "defend", x = 315, y = 114, radius = 80 }).error == "robot_research")
      Work.stop(desktop)
      local resume = call("robot_survey", t.orders[6])
      local confirmation = request(resume, {})
      assert(confirmation.started and not pending, api.table_to_json(confirmation))
      storage.test_phase = "robonet_resume"
      return
    elseif t.case == 5 then
      assert(
        t.cold.energy > 0 and t.cold.logistic_cell.transmitting and t.cold.logistic_cell.logistic_network == net,
        storage.last_report
      )
      log("PORT_REPOWERED_OK")
      for i = 1, 36 do
        local bot = assert(s.create_entity({
          name = "logistic-robot",
          force = desktop.force,
          position = {
            304 + (i % 6),
            111 + math.floor(i / 6),
          },
        }))
        bot.energy = 1
      end
      storage.test_phase = "robonet_charge"
      return
    else
      if elapsed % 600 == 0 then
        log("Robots " .. net.all_logistic_robots .. "/" .. net.all_construction_robots)
      end
      assert(net.all_logistic_robots <= 4 and net.all_construction_robots <= 3, "fleet overproduction")
      if net.all_logistic_robots < 4 or net.all_construction_robots < 3 then
        return
      end
      if not t.lost then
        local taken = 0
        for _, port in ipairs({ t.port, t.work.factory.port.entity }) do
          local inv = port.get_inventory(defines.inventory.roboport_robot)
          taken = inv.remove({ name = "construction-robot", count = 1 })
          if taken == 1 then
            break
          end
        end
        if taken == 0 then
          return
        end
        t.lost = _G.game.tick
        return
      end
      if _G.game.tick - t.lost < 600 then
        return
      end
      log("FLEET_REPLENISHED_OK")
      local duplicate = call("robot_survey", t.orders[4])
      assert(duplicate.error == "robot_managed", api.table_to_json(duplicate):sub(1, 140))
      local limits = call("robot_survey", { op = "fleet", construction = 5, logistic = 6 })
      assert(request(limits, {}).approval)
      action(desktop, "approve")
      storage.test_phase = "robonet_tune"
      return
    end
    t.cursor.destroy()
    robot_start(s, c, t.case + 1)
  elseif phase == "robonet_resume" and not o then
    assert(storage.companion_work.refill[t.work.factory.port.entity.unit_number])
    log("RESUMED_DELIVERY_OK")
    storage.test_phase = "done"
  elseif phase == "robonet_charge" then
    local stats = call("robot_survey", { op = "status" })
    if stats.waiting < 4 then
      assert(elapsed < 9000, "no charger queue")
      return
    end
    local info = call("robot_survey", { op = "optimize", x = 309, y = 100, radius = 14 })
    assert(info.charges and info.charges > 0 and info.terrain.anchors[1], api.table_to_json(info):sub(1, 140))
    log("CHARGER_QUEUE_OK")
    t.cursor.destroy()
    robot_start(s, c, 6)
  elseif phase == "robonet_tune" and not o then
    assert(storage.last_report:find("Verified the new automatic"), storage.last_report)
    local f = storage.companion_robot_factories[t.work.factory.port.entity.unit_number]
    assert(f.logistic == 6 and f.construction == 5)
    log("FLEET_RECONFIGURED_OK")
    t.cursor.destroy()
    robot_start(s, c, 5)
  end
end
