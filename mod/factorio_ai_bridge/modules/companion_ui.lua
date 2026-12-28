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
local function draw(p)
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
      message = "Try “follow me”, “check my power” or “craft iron-gear-wheel 5”. Review each job before approving.",
    })
  end
  for _, row in ipairs(lines) do
    append(pane, row)
  end
  pane.scroll_to_bottom()
end
function UI.say(p, text, from)
  from = from or "Engineer"
  local rows = history(p)
  -- Treat both player and model input as plain text in the GUI.
  text = text:gsub("%[", "("):gsub("%]", ")")
  rows[#rows + 1] = { from = from, message = text }
  if #rows > 80 then
    table.remove(rows, 1)
  end
  if window(p) then
    draw(p)
  elseif from ~= "You" then
    p.print("[Engineer] " .. text)
  end
end
function UI.clear(p)
  history(p)
  storage.companion_history[p.index] = {}
  local w = window(p)
  if w then
    w.compose.fai_chat_input.text = ""
  end
  draw(p)
end
function UI.draft(p, text)
  local w = window(p)
  if not w then
    return
  end
  local box = w.compose.fai_chat_input
  box.text = box.text == "" and text or box.text .. " " .. text
  box.focus()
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
  w.status.caption = state.status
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
  if not w then
    local width = math.max(440, math.min(580, math.floor(p.display_resolution.width / p.display_scale) - 60))
    local height = math.max(105, math.min(370, math.floor(p.display_resolution.height / p.display_scale) - 370))
    w = p.gui.screen.add({ type = "frame", name = root, direction = "vertical" })
    w.style.width = width
    local title = w.add({ type = "flow", direction = "horizontal" })
    title.drag_target = w
    title.add({ type = "label", caption = "Engineer", style = "frame_title" }).ignored_by_interaction = true
    local grip = title.add({ type = "empty-widget", style = "draggable_space_header" })
    grip.style.horizontally_stretchable = true
    grip.style.height = 24
    grip.drag_target = w
    button(title, "close", "Close", "Keep working in the background")
    w.add({ type = "label", name = "status", caption = "Ready" }).style.font_color = { 0.65, 0.85, 0.65 }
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
    local compose = w.add({ type = "flow", name = "compose", direction = "horizontal" })
    local box =
      compose.add({ type = "textfield", name = "fai_chat_input", text = "", lose_focus_on_confirm = false })
    box.style.horizontally_stretchable = true
    box.style.minimal_width = 120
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
    w.force_auto_center()
    draw(p)
  end
  w.compose.fai_chat_input.focus()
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
  elseif w and (id == "send" or (id == "input" and e.name == defines.events.on_gui_confirmed)) then
    local box = w.compose.fai_chat_input
    if action("send", box.text) then
      box.text = ""
    end
    box.focus()
  elseif w and id ~= "input" then
    action(id)
  end
end
return UI
