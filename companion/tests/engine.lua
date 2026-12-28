-- Only injected into a temporary copy by smoke_engine.py. Simulate the missing
-- local desktop player/socket while using real Factorio, real handlers and JSON.
local B, api = require("modules.builder"), helpers
local desktop, callbacks, wire, receiver = {}, {}, nil, nil
local commands = {add_command = function(name, _, cb) callbacks[name] = cb end}
local script = {on_event = function(_, cb) receiver = cb end}
local game = {is_multiplayer=function() return desktop.multiplayer end,
              get_player=function() return desktop end, tick=100}
local helpers = {table_to_json=api.table_to_json, json_to_table=api.json_to_table,
  send_udp=function(_, payload, _) wire = payload end}

-- INSERT_MODULE

function M.smoke()
  local s = _G.game.surfaces[1]
  desktop.index, desktop.name, desktop.position = 1, "Alice", {x=0,y=0}
  desktop.surface, desktop.force = s, _G.game.forces.player
  desktop.print = function(msg) log(msg) end
  desktop.get_item_count = function() return 0 end
  s.request_to_generate_chunks({0,0},2)
  s.force_generate_chunk_requests()
  local function cmd(name, value) callbacks["fai-"..name]({player_index=1,parameter=value}) end
  local index, session = 0, nil
  local function send(name,args,repeat_id)
    if not repeat_id then index=index+1 end
    local id = ("%08x"):format(index)..string.rep("f",24)
    wire=nil
    local payload="FC1 "..id.." 1\n"..api.table_to_json({cmd=name,args=args or {},session=session})
    receiver({payload=payload,source_port=45678,player_index=1})
    if not wire then return nil end
    local out=api.json_to_table(wire:match("\n(.*)$"))
    if out.ok then return out.data end
    return false
  end
  assert(send("poll")==nil)
  desktop.multiplayer=true
  cmd("link")
  assert(send("poll")==nil)
  desktop.multiplayer=false
  cmd("link")
  cmd("ask","hello")
  local poll=assert(send("poll"))
  assert(poll.event.question=="hello" and poll.context.surface=="nauvis")
  session=poll.session
  assert(send("poll",{},true).event.question=="hello")
  assert(not send("poll").event)
  assert(send("power").budget.use_w>=0)
  assert(send("audit").machines>=0)
  assert(send("production",{items={"iron-plate"}})["iron-plate"])
  assert(send("inventory",{items={"iron-plate"}})["iron-plate"]==0)
  assert(send("reply",{message="test"}).sent)
  assert(send("research_now")==false)
  assert(send("build")==false)
  assert(send("propose",{action="spawn"}).approval)
  cmd("approve","wrong")
  assert(#send("engineers")==0)
  local token=send("propose",{action="spawn"}).approval
  cmd("approve",token)
  assert(#send("engineers")==1)
  local follow=send("propose",{action="follow"}).approval
  cmd("approve",follow)
  cmd("approve",follow)
  assert(send("engineers")[1].queue==1)
  local e={action="solar",entities={{n="solar-panel",x=12.5,y=12.5}}}
  for _,o in pairs(s.find_entities_filtered{area={{5,5},{22,22}},type={"tree","simple-entity"}}) do o.destroy() end
  local tiles={}
  for x=5,22 do for y=5,22 do tiles[#tiles+1]={name="grass-1",position={x,y}} end end
  s.set_tiles(tiles)
  local result=send("propose",e)
  assert(result and result.approval and result.need["solar-panel"]==1,api.table_to_json({r=result}))
  cmd("cancel")
  cmd("approve",result.approval)
  assert(s.count_entities_filtered{type="entity-ghost"}==0)
  result=send("propose",e)
  game.tick=game.tick+7201
  cmd("approve",result.approval)
  assert(s.count_entities_filtered{type="entity-ghost"}==0)
  result=send("propose",e)
  cmd("approve",result.approval)
  B.tick({})
  assert(s.count_entities_filtered{type="entity-ghost"}==1)
  -- Exercise the actual Rust-generated blocks against Factorio placement.
  local function check_block(action, specs, x, y)
    for _,o in pairs(s.find_entities_filtered{area={{x-5,y-5},{x+24,y+22}},type={"tree","simple-entity","cliff"}}) do o.destroy() end
    local land={}
    for i=-5,24 do for j=-5,22 do
      land[#land+1]={name=(action=="steam" and j<0) and "water" or "grass-1",position={x+i,y+j}}
    end end
    s.set_tiles(land)
    local count=s.count_entities_filtered{type="entity-ghost"}
    for _,spec in ipairs(specs) do spec.x=spec.x+x; spec.y=spec.y+y end
    local proposal=send("propose",{action=action,entities=specs})
    assert(proposal and proposal.approval,api.table_to_json({result=proposal}))
    cmd("approve",proposal.approval)
    for _=1,20 do B.tick({}) end
    assert(s.count_entities_filtered{type="entity-ghost"}==count+#specs)
  end
  check_block("iron-plate",api.json_to_table([==[@@iron-plate@@]==]),-38,10)
  check_block("steam",api.json_to_table([==[@@steam@@]==]),15,-40)
  cmd("unlink")
  assert(send("poll")==nil)
  log("COMMANDER_SMOKE_OK")
end
return M
