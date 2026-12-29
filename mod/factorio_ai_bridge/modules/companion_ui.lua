-- Factorio owns the widgets. The conversation is private to this local save.
local UI = {}
local root = "fai_engineer_window"
local function history(p)
  storage.companion_history = storage.companion_history or {}
  local logs = storage.companion_history
  logs[p.index] = logs[p.index] or {}
  return logs[p.index]
end
local function window(p)
  return p.gui and p.gui.screen[root]
end
local function button(row, id, title, hint, style)
  local b = row.add({ type = "button", name = "fai_chat_" .. id, caption = title, tooltip = hint, style = style })
  b.style.minimal_width = 36
  return b
end
local function wrap(parent, name, width)
  local v = parent.add({ type = "label", name = name, caption = "" })
  v.style.single_line = false
  v.style.width = width
  return v
end
local function append(pane, row)
  local name = pane.add({ type = "label", caption = row.from })
  name.style.font = "default-bold"
  name.style.font_color = row.from == "You" and { 1, 0.77, 0.4 } or { 0.4, 0.9, 1 }
  local label = wrap(pane, nil, pane.tags.text_width)
  label.caption = row.message
end
local PAGE = 10
local function draw(p, ending)
  local w = window(p)
  if not w then
    return
  end
  local pane = w.messages
  pane.clear()
  local lines = history(p)
  if #lines == 0 then
    append(pane, {
      from = "Engineer",
      message = "Chat in your language. Try “optimize”, “follow me” or “build a gear line”. Review each job before approving.",
    })
  end
  ending = math.min(#lines, math.max(PAGE, ending or #lines))
  local start = math.max(1, ending - PAGE + 1)
  for i = start, ending do
    append(pane, lines[i])
  end
  w.navigation.fai_chat_older.enabled = start > 1
  w.navigation.fai_chat_newer.enabled = ending < #lines
  w.navigation.tags = { ending = ending }
  if ending == #lines then
    pane.scroll_to_bottom()
  else
    pane.scroll_to_top()
  end
end
function UI.say(p, text, from)
  from = from or "Engineer"
  local rows = history(p)
  -- Treat both player and model input as plain text in the GUI.
  text = text:gsub("%[", "("):gsub("%]", ")")
  -- Keep the number of live GUI elements bounded, including for pasted multiline data.
  local first = #rows + 1
  local start = 1
  while start <= #text do
    local stop = math.min(start + 1500, #text + 1)
    while stop <= #text and text:byte(stop) >= 128 and text:byte(stop) < 192 do
      stop = stop - 1
    end
    rows[#rows + 1] = { from = start == 1 and from or from .. " (continued)", message = text:sub(start, stop - 1) }
    start = stop
  end
  if window(p) then
    draw(p, from ~= "You" and first + PAGE - 1 or nil)
  elseif from ~= "You" then
    p.print("[Engineer] " .. (#text <= 1500 and text or "Long reply received. Open Engineer to read it."))
  end
end
function UI.clear(p)
  history(p)
  storage.companion_history[p.index] = {}
  local w = window(p)
  if w then
    w.compose.fai_chat_input.text = ""
    if w.fai_chat_long then
      w.fai_chat_long.text = ""
    end
  end
  draw(p)
end
local function input(w)
  return w.fai_chat_long.visible and w.fai_chat_long or w.compose.fai_chat_input
end
function UI.draft(p, text)
  local w = window(p)
  if not w then
    return
  end
  local box = input(w)
  box.text = box.text == "" and text or box.text .. " " .. text
  box.focus()
end
local function activity(w, width)
  local card = w.add({
    type = "frame",
    name = "activity",
    direction = "vertical",
    style = "inside_shallow_frame_with_padding_and_vertical_spacing",
  })
  card.style.horizontally_stretchable = true
  local header = card.add({ type = "flow", direction = "horizontal", name = "heading" })
  header.style.horizontally_stretchable = true
  local goal = header.add({ type = "label", name = "goal", caption = "" })
  goal.style.font = "default-bold"
  goal.style.font_color = { 1, 0.82, 0.47 }
  goal.style.horizontally_stretchable = true
  header.add({ type = "label", name = "timer", caption = "" }).style.font_color = { 0.75, 0.78, 0.8 }
  local phase = card.add({ type = "label", name = "phase", caption = "" })
  phase.style.font = "default-bold"
  local gauge = card.add({ type = "progressbar", name = "gauge", value = 0 })
  gauge.style.horizontally_stretchable = true
  gauge.style.height = 8
  local detail = wrap(card, "detail", width - 65)
  detail.style.maximal_height = 46
  card.add({ type = "label", name = "up_next", caption = "" }).style.font_color = { 0.76, 0.8, 0.84 }
  card.visible = false
end
local function show_activity(w, job)
  local card = w.activity
  card.visible = job ~= nil
  if not job then
    return
  end
  card.heading.goal.caption = job.title
  card.heading.timer.caption = job.elapsed or ""
  card.phase.caption = job.phase
  card.phase.style.font_color = job.blocked and { 1, 0.6, 0.32 } or { 0.4, 0.9, 1 }
  card.gauge.visible = job.ratio ~= nil
  if job.ratio then
    card.gauge.value = job.ratio
  end
  card.detail.caption = job.detail
  card.detail.tooltip = job.detail
  card.detail.visible = job.detail ~= ""
  card.up_next.caption = job.path
  card.up_next.visible = job.path ~= ""
end

-- Transient response details are separate from the save-backed chat log.
-- Reapply limits here so even an older relay cannot expand the panel.
local function plain(s, max)
  if type(s) ~= "string" then
    return ""
  end
  local t = {}
  for ch in s:gmatch("[^\128-\191][\128-\191]*") do
    if #t >= max then
      t[max] = "…"
      break
    end
    t[#t + 1] = ch
  end
  return (table.concat(t):gsub("%[", "("):gsub("%]", ")"):gsub("%c", " "))
end

function UI.details(a)
  local lines = {}
  local brief = plain(a.summary, 600)
  if brief ~= "" then
    lines[1] = "Summary   " .. brief
  end
  if type(a.tools) == "table" then
    for i = #a.tools, math.max(1, #a.tools - 5), -1 do
      local tool = a.tools[i]
      if type(tool) == "table" and type(tool.name) == "string" and tool.name:match("^[a-z][a-z0-9_]*$") then
        local text = plain(tool.name, 63) .. "   " .. plain(tool.input, 120)
        lines[#lines + 1] = text .. "\n  →  " .. (tool.output and plain(tool.output, 120) or "Running…")
      end
    end
  end
  return table.concat(lines, "\n")
end

function UI.refresh(p, state)
  if not p.gui then
    return
  end
  if not p.gui.top.fai_chat_toggle then
    button(p.gui.top, "toggle", "Engineer", "Open engineer chat")
  end
  local w = window(p)
  if not w then
    return
  end
  -- Recreate older serialized windows and preserve an unsent draft.
  if not w.activity or not w.navigation or not w.response or not w.details or not w.objective then
    UI.open(p)
    w = window(p)
  end
  w.status.caption = state.status
  w.objective.visible = state.headline ~= nil
  w.objective.caption = state.headline and (plain(state.headline, 48) .. "\n" .. plain(state.step, 48)) or ""
  w.objective.tooltip = state.plan or ""
  w.response.phase.caption = state.response or "Ready"
  w.response.phase.style.font_color = state.busy and { 0.4, 0.9, 1 } or { 0.74, 0.82, 0.85 }
  local toggle = w.response.fai_chat_details
  local text = state.busy and state.details or ""
  local expanded = not (storage.companion_collapsed and storage.companion_collapsed[p.index])
  toggle.visible = state.busy
  toggle.caption = expanded and "Hide" or "Details"
  w.details.visible = expanded and text ~= ""
  if w.details.body.caption ~= text then
    w.details.body.caption = text
    w.details.scroll_to_top()
  end
  local speed = w.response.fai_chat_tier
  speed.caption = state.tier == "fast" and "Fast" or "Normal"
  speed.style.font_color = state.tier == "fast" and { 0.6, 0.23, 0 } or { 0.08, 0.12, 0.14 }
  show_activity(w, state.work)
  local screen = math.floor(p.display_resolution.height / p.display_scale)
  local space = screen
    - 335
    - (state.headline and 52 or 0)
    - (w.fai_chat_long.visible and 94 or 0)
    - (state.work and 140 or 0)
    - (state.pending and 65 or 0)
  local detail_height = math.max(46, math.min(156, space - 92))
  w.details.style.height = detail_height
  if w.details.visible then
    space = space - detail_height - 5
  end
  w.messages.style.height = math.max(76, math.min(330, space))
  w.actions.visible = state.pending ~= nil
  w.review.visible = state.pending ~= nil
  if state.pending then
    w.review.caption = state.pending
  end
  w.options.fai_chat_read.caption = state.read and "Voice on" or "Voice off"
  w.compose.fai_chat_mic.enabled = state.online and not state.listening
  w.compose.fai_chat_mic.caption = state.listening and "Listening..." or "Dictate"
  w.options.fai_chat_link.caption = state.linked and "Unlink" or "Link"
end

function UI.open(p)
  if not p.gui then
    return
  end
  local w = window(p)
  local draft
  if w and (not w.activity or not w.navigation or not w.response or not w.details or not w.objective) then
    draft = input(w).text
    w.destroy()
    w = nil
  end
  if not w then
    local width = math.max(440, math.min(536, math.floor(p.display_resolution.width / p.display_scale) - 40))
    local height = math.max(105, math.min(370, math.floor(p.display_resolution.height / p.display_scale) - 370))
    w = p.gui.screen.add({ type = "frame", name = root, direction = "vertical" })
    w.style.width = width
    local title = w.add({ type = "flow", name = "navigation", direction = "horizontal" })
    title.drag_target = w
    title.add({ type = "label", caption = "Engineer", style = "frame_title" }).ignored_by_interaction = true
    local grip = title.add({ type = "empty-widget", style = "draggable_space_header" })
    grip.style.horizontally_stretchable = true
    grip.style.height = 24
    grip.drag_target = w
    button(title, "older", "Older", "Previous messages")
    button(title, "newer", "Newer", "Next messages")
    button(title, "close", "Close", "Keep working in the background")
    w.add({ type = "label", name = "status", caption = "Ready" }).style.font_color = { 0.65, 0.85, 0.65 }
    local objective = wrap(w, "objective", width - 40)
    objective.style.maximal_height = 46
    objective.style.font_color = { 1, 0.82, 0.44 }
    objective.visible = false
    local response = w.add({ type = "flow", direction = "horizontal", name = "response" })
    response.style.horizontally_stretchable = true
    local phase = response.add({ type = "label", name = "phase", caption = "Ready" })
    phase.style.horizontally_stretchable = true
    phase.style.font = "default-bold"
    phase.style.maximal_width = width - 218
    local details =
      button(response, "details", "Hide", "Show or hide model summaries and tool previews while waiting.")
    details.style.width = 76
    details.visible = false
    local speed = button(
      response,
      "tier",
      "Normal",
      "Switch Normal / Fast on the next request. Fast uses more allowance. Reasoning stays the same."
    )
    speed.style.width = 88
    local pane = w.add({
      type = "scroll-pane",
      name = "details",
      horizontal_scroll_policy = "never",
      vertical_scroll_policy = "auto",
    })
    pane.style.horizontally_stretchable = true
    pane.visible = false
    local body = wrap(pane, "body", width - 65)
    body.style.font_color = { 0.78, 0.84, 0.89 }
    activity(w, width)
    local pane = w.add({
      type = "scroll-pane",
      name = "messages",
      horizontal_scroll_policy = "never",
      vertical_scroll_policy = "auto",
      tags = { text_width = width - 65 },
    })
    pane.style.height = height
    pane.style.horizontally_stretchable = true
    local review = wrap(w, "review", width - 40)
    review.style.font_color = { 1, 0.8, 0.35 }
    local actions = w.add({ type = "flow", name = "actions" })
    button(actions, "approve", "Approve", "Run the displayed order once", "confirm_button")
    button(actions, "cancel", "Cancel", "Discard this proposal")
    local long = w.add({ type = "text-box", name = "fai_chat_long", text = "" })
    long.word_wrap = true
    long.style.horizontally_stretchable = true
    long.style.height = 86
    long.visible = false
    local compose = w.add({ type = "flow", name = "compose", direction = "horizontal" })
    local box =
      compose.add({ type = "textfield", name = "fai_chat_input", text = "", lose_focus_on_confirm = false })
    box.style.horizontally_stretchable = true
    box.style.minimal_width = 120
    button(compose, "expand", "+", "Toggle multiline editor. Press Send for a long message.")
    button(compose, "send", "Send", "Send the message or press Enter", "confirm_button")
    button(compose, "mic", "Dictate", "Listen once on Windows. Review the draft, then press Send.")
    local options = w.add({ type = "flow", name = "options", direction = "horizontal" })
    button(
      options,
      "give",
      "Give missing",
      "Hand over missing parts or ingredients from your backpack within reach"
    )
    button(options, "stop", "Stop", "Stop work and stay here")
    button(options, "read", "Voice off", "Toggle spoken replies on Windows")
    button(options, "clear", "Clear", "Erase this chat and cancel pending proposals. Approved work continues.")
    button(options, "link", "Link", "Connect or disconnect the local relay")
    w.auto_center = false
    -- Screen locations are physical pixels. Leave room for the top toolbar.
    w.location = { x = math.floor(12 * p.display_scale), y = math.floor(52 * p.display_scale) }
    if draft then
      box.text = draft
    end
    draw(p)
  end
  input(w).focus()
end

function UI.handle(p, e, action)
  local el = e.element
  if not (el and el.valid) then
    return
  end
  local id = el.name:match("^fai_chat_(%a+)$")
  if not id then
    return
  end
  local w = window(p)
  if id == "toggle" or id == "close" then
    if w then
      w.destroy()
    else
      UI.open(p)
    end
  elseif w and (id == "older" or id == "newer") then
    draw(p, w.navigation.tags.ending + (id == "older" and -PAGE or PAGE))
  elseif w and id == "details" then
    storage.companion_collapsed = storage.companion_collapsed or {}
    storage.companion_collapsed[p.index] = not storage.companion_collapsed[p.index]
  elseif w and id == "expand" then
    local old = input(w)
    w.fai_chat_long.visible = not w.fai_chat_long.visible
    w.compose.fai_chat_input.visible = not w.fai_chat_long.visible
    w.compose.fai_chat_expand.caption = w.fai_chat_long.visible and "-" or "+"
    local box = input(w)
    box.text = old.text
    old.text = ""
    box.focus()
  elseif w and (id == "send" or (id == "input" and e.name == defines.events.on_gui_confirmed)) then
    local box = input(w)
    if action("send", box.text) then
      box.text = ""
    end
    box.focus()
  elseif w and id ~= "input" and id ~= "long" then
    action(id)
  end
end
return UI
