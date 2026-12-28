-- The same restricted settings apply to a draft and to a reviewed live change.
-- Never take raw control_behavior, code, labels, tags or blueprint data from chat.
local C = {}
local kinds = {
  ["constant-combinator"] = "constant",
  ["arithmetic-combinator"] = "arithmetic",
  ["decider-combinator"] = "decider",
  ["selector-combinator"] = "selector",
  ["lamp"] = "gate",
  ["pump"] = "gate",
  ["assembling-machine"] = "gate",
  ["furnace"] = "gate",
  ["boiler"] = "gate",
  ["mining-drill"] = "gate",
  ["train-stop"] = "gate",
  ["agricultural-tower"] = "gate",
  ["asteroid-collector"] = "gate",
  ["ammo-turret"] = "gate",
  ["electric-turret"] = "gate",
  ["fluid-turret"] = "gate",
  ["artillery-turret"] = "gate",
  ["land-mine"] = "gate",
  ["loader"] = "gate",
  ["loader-1x1"] = "gate",
  ["inserter"] = "gate",
  ["transport-belt"] = "gate",
}
function C.kind(name)
  local proto = prototypes.entity[name]
  return proto and kinds[proto.type]
end
function C.dual(name)
  local k = C.kind(name)
  return k == "arithmetic" or k == "decider" or k == "selector"
end
function C.component(name)
  return name == "constant-combinator"
    or name == "arithmetic-combinator"
    or name == "decider-combinator"
    or name == "selector-combinator"
    or name == "small-lamp"
end
local function int(n)
  assert(type(n) == "number" and n % 1 == 0 and n >= -2147483648 and n <= 2147483647)
  return n
end
local function sig(s)
  assert(type(s) == "string" and #s <= 130)
  local name, quality = s:match("^([^@]+)@([^@]+)$")
  name = name or s
  local t, n = name:match("^(%a+):(.+)$")
  name = n or name
  if not t then
    if prototypes.virtual_signal[name] then
      t = "virtual"
    elseif prototypes.item[name] then
      t = "item"
    elseif prototypes.fluid[name] then
      t = "fluid"
    end
  end
  assert(
    (t == "virtual" and prototypes.virtual_signal[name])
      or (t == "item" and prototypes.item[name])
      or (t == "fluid" and prototypes.fluid[name])
  )
  assert(not quality or (t == "item" and prototypes.quality[quality]))
  return { type = t, name = name, quality = quality }
end
function C.name(v)
  if not v or not v.name then
    return
  end
  return ((v.type == "fluid" and prototypes.item[v.name]) and "fluid:" or "")
    .. v.name
    .. ((v.quality and v.quality ~= "normal") and "@" .. v.quality or "")
end
local function nets(n)
  if not n or n == "both" then
    return nil
  end
  assert(n == "red" or n == "green")
  return { red = n == "red", green = n == "green" }
end
local function color(n)
  if n and n.red ~= n.green then
    return n.red and "red" or "green"
  end
end
local compare = {
  ["<"] = "<",
  [">"] = ">",
  ["="] = "=",
  ["!="] = "≠",
  ["≠"] = "≠",
  [">="] = "≥",
  ["≥"] = "≥",
  ["<="] = "≤",
  ["≤"] = "≤",
}
local arithmetic = {
  ["+"] = true,
  ["-"] = true,
  ["*"] = true,
  ["/"] = true,
  ["%"] = true,
  ["^"] = true,
  ["<<"] = true,
  [">>"] = true,
  AND = true,
  OR = true,
  XOR = true,
}
local function cond(a, decider)
  local out = { first_signal = sig(a.left), comparator = assert(compare[a.op]) }
  if type(a.right) == "number" then
    out.constant = int(a.right)
  else
    out.second_signal = sig(a.right)
  end
  if decider then
    assert(not a.join or a.join == "and" or a.join == "or")
    out.compare_type = a.join or "or"
    out.first_signal_networks = nets(a.left_net)
    out.second_signal_networks = nets(a.right_net)
  end
  return out
end
local function outputs(list)
  local result = {}
  assert(type(list) == "table" and #list <= 32)
  for _, v in ipairs(list) do
    local entry = {
      signal = sig(v.signal),
      copy_count_from_input = v.copy ~= false and v.count == nil,
      networks = nets(v.net),
    }
    if not entry.copy_count_from_input then
      entry.constant = int(v.count or 1)
    end
    result[#result + 1] = entry
  end
  return result
end
local function compile(name, a)
  local k = C.kind(name)
  assert(k and k == a.kind)
  if k == "constant" then
    local filters = {}
    assert(type(a.signals) == "table" and #a.signals > 0 and #a.signals <= 100)
    for i, v in ipairs(a.signals) do
      local f = sig(v.signal)
      assert(f.name ~= "signal-each" and f.name ~= "signal-anything" and f.name ~= "signal-everything")
      f.quality = f.quality or "normal"
      f.comparator = "="
      f.index, f.count = i, int(v.count)
      filters[i] = f
    end
    return { sections = { sections = { { index = 1, filters = filters } } }, is_on = a.enabled ~= false }
  elseif k == "arithmetic" then
    assert(arithmetic[a.op])
    local r = { operation = a.op, output_signal = sig(a.out) }
    for _, pair in ipairs({ { "left", "first" }, { "right", "second" } }) do
      local x, y = pair[1], pair[2]
      if type(a[x]) == "number" then
        r[y .. "_constant"] = int(a[x])
      else
        r[y .. "_signal"] = sig(a[x])
        r[y .. "_signal_networks"] = nets(a[x .. "_net"])
      end
    end
    if r.output_signal.name == "signal-each" then
      assert(
        (r.first_signal and r.first_signal.name == "signal-each")
          or (r.second_signal and r.second_signal.name == "signal-each")
      )
    end
    return { arithmetic_conditions = r }
  elseif k == "decider" then
    assert(type(a.conditions) == "table" and #a.conditions > 0 and #a.conditions <= 32 and #a.outputs > 0)
    local r = { conditions = {}, outputs = outputs(a.outputs) }
    for i, v in ipairs(a.conditions) do
      r.conditions[i] = cond(v, true)
    end
    if a.otherwise and #a.otherwise > 0 then
      r.else_outputs = outputs(a.otherwise)
    end
    return { decider_conditions = r }
  elseif k == "selector" then
    local op = a.op
    local r = { operation = op }
    if op == "count" then
      r.count_signal = sig(a.out)
    elseif op == "select" then
      r.select_max = a.max ~= false
      if a.compare then
        r.index_comparator = assert(compare[a.compare])
      end
      if type(a.index) == "string" then
        r.index_signal = sig(a.index)
      else
        r.index_constant = int(a.index or 0)
      end
    elseif op == "random" then
      r.random_update_interval = int(a.interval)
      assert(r.random_update_interval > 0)
    elseif op == "quality-select" then
      r.select_highest_quality = a.max ~= false
    elseif op == "quality-filter" then
      assert(prototypes.quality[a.quality])
      r.quality_filter = { quality = a.quality, comparator = assert(compare[a.compare or "="]) }
    elseif op == "quality-transfer" then
      r.quality_destination_signal = sig(a.out)
      if a.left then
        r.select_quality_from_signal = true
        r.quality_source_signal = sig(a.left)
      else
        assert(prototypes.quality[a.quality])
        r.select_quality_from_signal = false
        r.quality_source_static = a.quality
      end
    elseif op == "time" then
      if a.out then
        r.game_tick_signal = sig(a.out)
      end
      if a.day then
        r.day_tick_signal = sig(a.day)
      end
      if a.length then
        r.day_length_signal = sig(a.length)
      end
      assert(a.out or a.day or a.length)
    else
      assert(op == "stack-size" or op == "rocket-capacity")
    end
    return r
  else
    local r = {}
    if a.left then
      r.circuit_enabled = true
      r.circuit_condition = cond(a, false)
    end
    if a.read then
      local t = prototypes.entity[name].type
      assert(t == "inserter" or t == "transport-belt")
      assert(a.read == "pulse" or a.read == "hold" or a.read == "off")
      r.circuit_read_hand_contents = a.read ~= "off"
      r.circuit_contents_read_mode = a.read == "hold" and 1 or 0
    end
    assert(next(r))
    return r
  end
end
function C.compile(name, a)
  local ok, value = pcall(compile, name, a)
  if ok then
    return value
  end
end
local function unpack_cond(c)
  return {
    left = C.name(c.first_signal),
    right = C.name(c.second_signal) or c.constant or 0,
    op = c.comparator,
    join = c.compare_type,
    left_net = color(c.first_signal_networks),
    right_net = color(c.second_signal_networks),
  }
end
local function unpack_outputs(list)
  local out = {}
  for i, v in ipairs(list or {}) do
    local row = { signal = C.name(v.signal), copy = v.copy_count_from_input ~= false, net = color(v.networks) }
    if not row.copy then
      row.count = v.constant or 1
    end
    out[i] = row
  end
  return out
end
function C.describe(name, cb)
  local k = C.kind(name)
  if not k or not cb then
    return
  end
  local a = { kind = k }
  if k == "constant" then
    a.enabled = cb.is_on ~= false
    a.signals = {}
    local groups = cb.sections and cb.sections.sections or {}
    if #groups > 1 then
      a.managed = true
    end
    for _, s in pairs(groups) do
      if s.group and s.group ~= "" or s.active == false or (s.multiplier and s.multiplier ~= 1) then
        a.managed = true
      end
      for _, f in pairs(s.filters or {}) do
        if #a.signals < 100 then
          a.signals[#a.signals + 1] = { signal = C.name(f.value or f), count = f.count or f.min or 0 }
        else
          a.truncated = true
        end
      end
    end
  elseif k == "arithmetic" then
    local c = cb.arithmetic_conditions or {}
    a.left, a.right =
      C.name(c.first_signal) or c.first_constant or 0, C.name(c.second_signal) or c.second_constant or 0
    a.left_net, a.right_net = color(c.first_signal_networks), color(c.second_signal_networks)
    a.out, a.op = C.name(c.output_signal), c.operation
  elseif k == "decider" then
    local c = cb.decider_conditions or {}
    a.conditions = {}
    for i, v in ipairs(c.conditions or {}) do
      a.conditions[i] = unpack_cond(v)
    end
    a.outputs = unpack_outputs(c.outputs)
    a.otherwise = unpack_outputs(c.else_outputs)
  elseif k == "selector" then
    a.op = cb.operation
    if a.op == "select" then
      a.index = C.name(cb.index_signal) or cb.index_constant or 0
      a.max = cb.select_max ~= false
      a.compare = cb.index_comparator
    elseif a.op == "count" then
      a.out = C.name(cb.count_signal)
    elseif a.op == "quality-filter" then
      if type(cb.quality_filter) == "table" then
        a.compare, a.quality = cb.quality_filter.comparator, cb.quality_filter.quality
      else
        a.quality = cb.quality_filter
      end
    elseif a.op == "quality-transfer" then
      a.out = C.name(cb.quality_destination_signal)
      if cb.select_quality_from_signal then
        a.left = C.name(cb.quality_source_signal)
      else
        a.quality = cb.quality_source_static
      end
    elseif a.op == "time" then
      a.out = C.name(cb.game_tick_signal)
      a.day, a.length = C.name(cb.day_tick_signal), C.name(cb.day_length_signal)
    elseif a.op == "random" then
      a.interval = cb.random_update_interval
    elseif a.op == "quality-select" then
      a.max = cb.select_highest_quality ~= false
    end
  else
    if cb.circuit_condition then
      a = unpack_cond(cb.circuit_condition)
      a.kind = k
      a.enabled = cb.circuit_enabled == true
    end
    if cb.circuit_read_hand_contents then
      a.read = cb.circuit_contents_read_mode == 1 and "hold" or "pulse"
    end
  end
  return a
end
-- Explicit ends keep feedback loops and independent red/green networks distinct.
function C.port(name, col, side, is_source)
  if col ~= "red" and col ~= "green" then
    return
  end
  if side and side ~= "in" and side ~= "out" then
    return
  end
  local n = col == "red" and 1 or 2
  if C.dual(name) and (side == "out" or not side and is_source) then
    n = n + 2
  end
  return n
end
function C.edge(a, i, b, j)
  if i < 1 or i > 4 or j < 1 or j > 4 or i % 2 ~= j % 2 then
    return
  end
  return {
    from = a,
    to = b,
    color = i % 2 == 1 and "red" or "green",
    source = i > 2 and "out" or "in",
    target = j > 2 and "out" or "in",
  }
end
function C.key(a, i, b, j)
  if a > b or a == b and i > j then
    a, b, i, j = b, a, j, i
  end
  return a .. ":" .. i .. ":" .. b .. ":" .. j
end
return C
