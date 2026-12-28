-- Completed conversations belong to this player and this save, never a relay address.
local D = {}

local function append(d, question, answer)
  d.last = d.last + 1
  d.rows[d.last] = { question = question, answer = answer }
end

local function get(p)
  storage.companion_dialog = storage.companion_dialog or {}
  local d = storage.companion_dialog[p.index]
  if not d then
    d = { first = 1, last = 0, rows = {} }
    storage.companion_dialog[p.index] = d
    -- Import what is still available in pre-0.5 saves once. Skip connection chatter.
    local question
    for _, row in ipairs((storage.companion_history or {})[p.index] or {}) do
      if row.from == "You" then
        question = row.message
      elseif question and row.from == "Engineer" then
        append(d, question, row.message)
        question = nil
      elseif row.from == "Order" then
        append(d, "Historical order preview", row.message)
      end
    end
  end
  return d
end

function D.clear(p)
  -- A cleared save is already migrated. Never import new connection notices as answers.
  storage.companion_dialog = storage.companion_dialog or {}
  storage.companion_dialog[p.index] = { first = 1, last = 0, rows = {} }
end

function D.record(p, question, answer)
  append(get(p), question or "Game update", answer)
end

function D.cursor(p)
  local d = get(p)
  return { first = d.first, last = d.last, summary = d.summary }
end

function D.page(p, a)
  local d = get(p)
  assert(a.start >= d.first and a.start <= a.last and a.last <= d.last)
  local rows, size = {}, 0
  for i = a.start, math.min(a.last, a.start + 199) do
    local row = d.rows[i]
    local n = #row.question + #row.answer
    if size + n > 512000 and #rows > 0 then
      break
    end
    rows[#rows + 1] = row
    size = size + n
  end
  return { start = a.start, rows = rows }
end

function D.compact(p, through, summary)
  local d = get(p)
  assert(type(summary) == "string" and #summary > 0 and #summary <= 1024 * 1024)
  assert(through == math.floor(through) and through >= d.first and through <= d.last)
  for i = d.first, through do
    d.rows[i] = nil
  end
  d.first, d.summary = through + 1, summary
  return { first = d.first }
end

return D
