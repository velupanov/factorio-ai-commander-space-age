-- Single-player opt-in only. Link state, chat, approval and retry buffers disappear on load.
-- Inspired by Factorio Serf's localhost transport. FC1 pulls one reply fragment per request.
local M = {}
local port, session, owner, pending, last, queue, next_audit
local CHUNK = 48000
local function active()
  return owner and not game.is_multiplayer() and game.get_player(owner)
end

local function ask(player, text)
  if not active() or owner ~= player.index then
    player.print("Use /fai-link first in single player.")
  elseif not text or not text:find("%S") or #text > 2000 then
    player.print("Use /fai-ask TEXT (up to 2000 bytes).")
  elseif #queue >= 8 then
    player.print("Commander is busy. Please try again later.")
  else
    queue[#queue+1] = { question = text, player = player.name }
    player.print(session and "Commander received your question." or "Queued. Waiting for the Windows relay and Mac.")
  end
end

function M.chat(e)
  if active() and owner == e.player_index and type(e.message) == "string" and
     e.message:lower():match("^[@!]ai ") then
    ask(game.get_player(owner), e.message:sub(5))
    return true
  end
end

function M.tick()
  if active() then pcall(helpers.recv_udp, owner) end
end

function M.alert(power)
  if not session or not active() or #queue > 0 then return end
  for _, net in ipairs(power.networks or {}) do
    if net.sampled > 0 and net.satisfaction < storage.config.power_threshold and
       power.surface == game.get_player(owner).surface.name then
      queue[1] = { alert = "low_power", satisfaction = net.satisfaction }
      break
    end
  end
end

local blocks = {
  solar = {"solar-panel", "accumulator", "substation"},
  steam = {"boiler", "steam-engine", "offshore-pump", "pipe", "transport-belt", "inserter", "small-electric-pole"},
  smelting = {"stone-furnace", "transport-belt", "inserter", "small-electric-pole"},
}

local function snapshot(player)
  local unlocked = {}
  for _, name in ipairs({"assembling-machine-1", "assembling-machine-2", "assembling-machine-3",
                         "solar-panel", "accumulator", "substation", "boiler", "steam-engine", "offshore-pump",
                         "pipe", "transport-belt", "inserter", "small-electric-pole", "stone-furnace"}) do
    local recipe = player.force.recipes[name]
    unlocked[name] = recipe and recipe.enabled or false
  end
  return {x = math.floor(player.position.x), y = math.floor(player.position.y),
          surface = player.surface.name, unlocked = unlocked}
end

local function propose(h, p, a, id)
  local s, desc = p.surface.name
  local action = a.action
  local proposal = { surface = s, action = action, code = id:sub(1,8), expires = game.tick + 7200 }
  local result = {}
  local allowed = (action == "iron-plate" or action == "copper-plate") and blocks.smelting or
                  (action == "solar" or action == "steam") and blocks[action]
  if allowed then
    assert(s == "nauvis" and type(a.entities) == "table" and #a.entities >= 1 and #a.entities <= 500)
    local list = {}
    local minx, maxx, miny, maxy = math.huge, -math.huge, math.huge, -math.huge
    for _, e in ipairs(a.entities) do
      local found = false
      for _, name in ipairs(allowed) do if e.n == name then found = true; break end end
      assert(found and (not e.d or e.d == 0 or e.d == 4 or e.d == 8 or e.d == 12))
      assert(math.abs(e.x - p.position.x) <= 512 and math.abs(e.y - p.position.y) <= 512)
      list[#list+1] = {n = e.n, x = e.x, y = e.y, d = e.d or 0}
      minx, maxx = math.min(minx, e.x), math.max(maxx, e.x)
      miny, maxy = math.min(miny, e.y), math.max(maxy, e.y)
    end
    local build = { mode = "ghost", atomic = true, surface = s, entities = list }
    local check = h.check_placement(build)
    result.need, result.preflight, result.conflicts = check.need, check.preflight, check.conflicts
    if check.preflight.conflict > 0 or not next(check.need) then return result end
    result.missing_from_backpack = {}
    desc = ("%s ghosts on %s, centers (%g,%g) to (%g,%g)."):format(action, s, minx, miny, maxx, maxy)
    for _, name in ipairs(allowed) do
      local count = check.need[name] or 0
      desc = desc .. " " .. count .. " " .. name
      result.missing_from_backpack[name] = math.max(0, count - p.get_item_count(name))
    end
    build.dry_run = nil
    proposal.build = build
  elseif action == "spawn" then
    desc = "Spawn or locate the main engineer near you without a starter kit."
  elseif action == "follow" then
    desc = "Queue five minutes of following you for the main engineer."
  elseif action == "stop" then
    desc = "Clear the main engineer's current queue."
  else
    error("Unknown proposal")
  end
  pending = proposal
  result.approval = proposal.code
  p.print("[Commander] " .. desc .. " Use /fai-approve " .. pending.code ..
          " within 2 game minutes or /fai-cancel. Only the latest proposal is valid.")
  return result
end

local function approve(h, e)
  local p = active()
  if not p or e.player_index ~= owner then return end
  local a = pending
  if not a or a.code ~= e.parameter or a.expires < game.tick or a.surface ~= p.surface.name then
    p.print("No matching current proposal on this surface.")
    return
  end
  pending = nil
  local ok, res = pcall(function()
    if a.build then return h.build(a.build) end -- atomic preflight is repeated by the builder
    if a.action == "spawn" then
      return h.spawn_ai_engineer({id = "main", surface = a.surface, position = p.position, no_starter_kit = true})
    end
    return h.control_agent({id = "main", action = a.action, params = {player = owner, ticks = 18000}})
  end)
  if not ok or not res or res.accepted == false then
    p.print("Action rejected. Check location, placement conflicts and engineer status.")
  else
    p.print("Commander accepted " .. a.action .. (res.job and (" (job " .. res.job .. ")") or ""))
  end
end

local function dispatch(h, p, r, id, source)
  local cmd, a = r.cmd, r.args or {}
  if cmd == "poll" and not session then
    port, session, next_audit = source, id, game.tick + 18000
    p.print("[Commander] Connected. Use /fai-ask and keep the game unpaused.")
  end
  if source ~= port or (cmd ~= "poll" and r.session ~= session) then return {relink = true} end
  if cmd == "poll" then
    local event = table.remove(queue, 1)
    if not event and game.tick >= next_audit then
      event = {alert = "audit"}
      next_audit = game.tick + 18000
    end
    return {session = session, event = event, context = event and snapshot(p) or nil}
  end
  if cmd == "reply" then return h.chat_reply({message = a.message}) end
  if cmd == "propose" then return propose(h, p, a, id) end
  local q = {surface = p.surface.name}
  if cmd == "power" then return {budget = h.power_budget(q), sample = h.power(q)} end
  if cmd == "audit" then
    q.center, q.radius = p.position, math.min(128, math.max(8, tonumber(a.radius) or 64))
    return h.audit_existing_factory(q)
  end
  if cmd == "production" then
    assert(type(a.items) == "table" and #a.items <= 24)
    q.items = a.items
    return h.production(q)
  end
  if cmd == "inventory" then
    local counts = {}
    assert(type(a.items) == "table" and #a.items <= 24)
    for _, item in ipairs(a.items) do
      if prototypes.item[item] then counts[item] = p.get_item_count(item) end
    end
    return counts
  end
  if cmd == "engineers" then return h.agent_status({}) end
  error("Unknown command")
end

local function packet(h, e)
  local p = active()
  if not p or e.player_index ~= owner then return end
  local id, index, body = e.payload:match("^FC1 (%x+) (%d+)\n(.*)$")
  if not id or #id ~= 32 or #body > CHUNK then return end
  index = tonumber(index)
  if not last or last.id ~= id or last.port ~= e.source_port then
    if index ~= 1 then return end
    local ok, data = pcall(function()
      return dispatch(h, p, helpers.json_to_table(body), id, e.source_port)
    end)
    local encoded, out = pcall(helpers.table_to_json, {ok = ok, data = ok and data or nil})
    if not encoded or #out > 64 * CHUNK then out = '{"ok":false}' end
    local parts, start = {}, 1
    while start <= #out do
      local stop = math.min(start + CHUNK, #out + 1)
      while stop <= #out and out:byte(stop) >= 128 and out:byte(stop) < 192 do stop = stop - 1 end
      parts[#parts+1] = out:sub(start,stop-1)
      start = stop
    end
    last = {port = e.source_port, id = id, parts = parts}
  end
  if last.parts[index] then
    local header = ("FC1 %s %d %d\n"):format(id, index, #last.parts)
    helpers.send_udp(e.source_port, header .. last.parts[index], owner)
  end
end

function M.register(h)
  commands.add_command("fai-link", "Enable the local single-player relay for this load.", function(e)
    if not e.player_index or game.is_multiplayer() then return end
    owner, queue, pending, session, last, port = e.player_index, {}, nil, nil, nil, nil
    game.get_player(owner).print("Waiting for the local relay. Use /fai-unlink to disconnect.")
  end)
  commands.add_command("fai-unlink", "Disable the relay.", function(e)
    if active() and e.player_index == owner then
      owner, pending, session, last, queue, port = nil, nil, nil, nil, nil, nil
      game.get_player(e.player_index).print("Commander disconnected.")
    end
  end)
  commands.add_command("fai-ask", "Send a question to Commander.", function(e)
    if e.player_index and not game.is_multiplayer() then ask(game.get_player(e.player_index), e.parameter) end
  end)
  commands.add_command("fai-approve", "Approve one displayed proposal.", function(e) approve(h, e) end)
  commands.add_command("fai-cancel", "Cancel pending approval.", function(e)
    if active() and e.player_index == owner then pending = nil; active().print("Proposal cancelled.") end
  end)
  script.on_event(defines.events.on_udp_packet_received, function(e) pcall(packet, h, e) end)
end

return M
