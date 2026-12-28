-- Show the exact local proposal on the ground, without placing any ghosts.
local P = {}
function P.clear()
  if not storage.companion_preview then
    return
  end
  for _, drawing in ipairs(storage.companion_preview) do
    if drawing.valid then
      drawing.destroy()
    end
  end
  storage.companion_preview = nil
end

function P.show(p, o)
  P.clear()
  if not o.circuit and not o.robot and not o.beacons and not o.works and not o.line and not o.refit then
    return
  end
  local list = {}
  storage.companion_preview = list
  local function add(draw, opts)
    opts.surface = p.surface
    opts.time_to_live = 7200
    list[#list + 1] = draw(opts)
  end
  local belt, power, machine, output = { 0.3, 0.8, 1 }, { 1, 0.8, 0.22 }, { 0.5, 1, 0.47 }, { 1, 0.55, 0.23 }
  local function box(x, y, half, color)
    add(rendering.draw_rectangle, {
      color = color,
      width = 3,
      filled = false,
      left_top = { x - half, y - half },
      right_bottom = {
        x + half,
        y + half,
      },
    })
  end
  local function label(pos, text, color)
    add(rendering.draw_text, {
      target = { pos.x, pos.y - 0.8 },
      color = color,
      scale = 1.2,
      alignment = "center",
      use_rich_text = false,
      text = text,
    })
  end
  if o.circuit then
    for _, e in ipairs(o.circuit) do
      box(e.position.x, e.position.y, 0.6, power)
      label(e.position, "#" .. e.unit_number, power)
    end
    for _, w in ipairs(o.circuit.wires) do
      add(rendering.draw_line, {
        from = w.x.position,
        to = w.y.position,
        width = w.remove and 5 or 3,
        color = w.i % 2 == 1 and { 1, 0.1, 0.1 } or machine,
      })
    end
    return
  end
  if o.robot then
    local w = o.robot
    for _, row in ipairs(w.rows) do
      box(
        row.position.x,
        row.position.y,
        prototypes.entity[row.name].tile_width / 2,
        row.name == "roboport" and machine or belt
      )
      if row.gun and row.gun.valid then
        label(row.gun.position, "Feed ammunition", power)
      end
    end
    if w.edit then
      label(w.edit.pos, "Set " .. w.edit.count .. " " .. w.edit.item, power)
    end
    if w.tune then
      label(w.tune.pos, "Update robot limits", power)
    end
    if w.load then
      label(w.load.pos, "Insert robots", power)
    end
    for _, e in ipairs(w.repower or {}) do
      if e.valid then
        label(e.position, "Connect power", power)
      end
    end
    return
  end
  if o.beacons then
    for _, row in ipairs(o.beacons) do
      box(row.position.x, row.position.y, 1.5, power)
      label(row.position, row.count .. " " .. o.item, power)
    end
    return
  end
  if o.works then
    local w = o.works
    if w.at then
      label(w.at, "Change schedule", power)
      label(w.load.position, "Load until full", machine)
      label(w.unload.position, "Unload until empty", belt)
    end
    for _, row in ipairs(w.rows) do
      box(row.position.x, row.position.y, row.half, row.stop and machine or belt)
    end
    for _, v in ipairs(w.clear or {}) do
      box(v.position.x, v.position.y, 0.65, { 1, 0.2, 0.1 })
      label(v.position, "Remove " .. v.name, output)
    end
    return
  end
  if o.refit then
    local red = { 1, 0.22, 0.2 }
    for i, slot in ipairs(o.refit.old) do
      box(slot.x, slot.y, slot.burner and 1 or 1.5, red)
      label(slot, "Remove " .. slot.name, red)
      label({ x = slot.x, y = slot.y + 1.4 }, "Build " .. o.refit.replace[i], machine)
    end
    for _, spec in ipairs(o.refit.extra) do
      box(spec.x, spec.y, spec.half, machine)
      if spec.item then
        label(spec, "Reuse " .. spec.name, machine)
      end
    end
    return
  end
  for _, span in ipairs(o.line.links) do
    add(rendering.draw_line, { from = span[1], to = span[2], width = 3, color = power })
  end
  for _, e in ipairs(o.build.entities) do
    if e.n == "small-electric-pole" then
      box(e.x, e.y, 0.31, power)
    elseif e.n == "iron-chest" then
      box(e.x, e.y, 0.45, output)
      label(e, "Output", output)
    elseif e.r or e.n == "stone-furnace" then
      box(e.x, e.y, e.r and 1.45 or 0.95, machine)
      label(e, e.r or e.n, machine)
    elseif e.n == "transport-belt" then
      local dir = ({ [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } })[e.d]
      add(
        rendering.draw_line,
        { from = { e.x, e.y }, to = { e.x + dir[1] * 0.92, e.y + dir[2] * 0.92 }, color = belt, width = 6 }
      )
    else
      box(e.x, e.y, 0.36, belt)
    end
  end
  for _, tap in ipairs(o.line.taps) do
    local pos = tap.entity.position
    box(pos.x, pos.y, 0.5, belt)
    label(pos, tap.item, belt)
  end
  if o.line.target then
    box(o.line.x, o.line.y, o.line.burner and 1.02 or 1.52, machine)
    label(o.line.target.position, "Repair " .. o.item, machine)
  end
  if o.station_site then
    local pos = o.station_site
    box(pos.x, pos.y, 1.45, machine)
    label(pos, "Parts workshop", machine)
  end
end
return P
