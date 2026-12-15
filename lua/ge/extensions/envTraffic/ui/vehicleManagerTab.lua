local M={}
local im=ui_imgui
local vehicleCycler=require('envTraffic/manual/vehicleCycler')

function M.render(s)
  local rows=s.geLuaVehicles or {}
  local selected=s.geLuaSelectedId
  local nativeRows=envTraffic.getNativeVehicles()
  local owners=vehicleCycler.playerOwners()
  im.Text(string.format('Vehicles: %d GELua + %d BeamNG | GELua control: %s',
    #rows,#nativeRows,selected and ('#'..selected) or 'none'))
  im.TextWrapped('Spawn adds independent vehicles. Control changes input and camera, and releases any previously controlled VLua traffic vehicle. Native audio hosts remain per-car.')
  local kinds=envTraffic.geLuaGetTypes()
  im.TextUnformatted('GELua types: '..(kinds.car and 'car ' or '')..(kinds.helicopter and 'helicopter ' or '')
    ..(kinds.plane and 'plane ' or '')..(kinds.boat and 'boat ' or '')
    ..' | Plane: '..(kinds.plane and 'prototype' or 'not installed')..' | Boat: '..(kinds.boat and 'installed' or 'not installed'))
  local voices={}
  for _,v in ipairs((s.nativeAudio and s.nativeAudio.voices) or {}) do voices[v.geluaId]=v end
  if #rows==0 and #nativeRows==0 then
    im.TextUnformatted('No vehicles available.')
    return
  end
  local tableOK=type(im.BeginTable)=='function' and type(im.EndTable)=='function'
    and type(im.TableNextRow)=='function' and type(im.TableSetColumnIndex)=='function'
  local opened=tableOK and im.BeginTable('envTrafficManagedVehicles',6) or false
  if opened and type(im.TableSetupColumn)=='function' and type(im.TableHeadersRow)=='function' then
    for _,label in ipairs({'ID','Type','Model','Audio host','Control / Recovery','Delete'}) do im.TableSetupColumn(label) end
    im.TableHeadersRow()
  end
  for _,v in ipairs(rows) do
    if opened then im.TableNextRow();im.TableSetColumnIndex(0) end
    im.TextUnformatted('#'..tostring(v.id))
    if opened then im.TableSetColumnIndex(1) else im.SameLine() end
    im.TextUnformatted(v.kind or '?')
    if opened then im.TableSetColumnIndex(2) else im.SameLine() end
    im.TextUnformatted(v.model or '?')
    if opened then im.TableSetColumnIndex(3) else im.SameLine() end
    local voice=voices[v.id]
    if v.kind=='helicopter' then im.TextUnformatted('Rotor SFX')
    elseif v.kind=='plane' then im.TextUnformatted('Prototype / no native engine audio')
    elseif voice and voice.active then im.TextUnformatted('#'..tostring(voice.carrierId)..' '..tostring(voice.preset or 'native'))
    elseif voice and voice.error then im.TextUnformatted('Error: '..tostring(voice.error))
    else im.TextUnformatted('No native preset') end
    if opened then im.TableSetColumnIndex(4) else im.SameLine() end
    local player=owners['gelua:'..v.id]
    if player~=nil and not v.playerSelectable then im.TextUnformatted('Controlling (P'..(player+1)..')')
    elseif not v.playerSelectable then im.TextDisabled('Pursuit Manager')
    elseif im.SmallButton((player~=nil and ('Controlling (P'..(player+1)..')') or selected==v.id and 'Controlling' or 'Control')..'##geLuaControl'..v.id) then
      local ok,reason=envTraffic.geLuaSelect(v.id)
      if not ok then log('E','EnvTrafficUI','GELua control: '..tostring(reason)) end
    end
    im.SameLine()
    if v.kind=='car' and im.SmallButton('Repair##geLuaRepair'..v.id) then
      local ok,reason=envTraffic.geLuaRepair(v.id)
      if not ok then log('E','EnvTrafficUI','GELua repair: '..tostring(reason)) end
    end
    if v.kind=='car' then im.SameLine() end
    if im.SmallButton('Respawn##geLuaReset'..v.id) then
      local ok,reason=envTraffic.geLuaReset(v.id)
      if not ok then log('E','EnvTrafficUI','GELua respawn: '..tostring(reason)) end
    end
    if opened then im.TableSetColumnIndex(5) else im.SameLine() end
    if im.SmallButton('Delete##geLuaDelete'..v.id) then
      local ok,reason=envTraffic.geLuaDelete(v.id)
      if not ok then log('E','EnvTrafficUI','GELua delete: '..tostring(reason)) end
    end
  end
  for _,v in ipairs(nativeRows) do
    if opened then im.TableNextRow();im.TableSetColumnIndex(0) end
    im.TextUnformatted('B#'..tostring(v.id))
    if opened then im.TableSetColumnIndex(1) else im.SameLine() end
    im.TextUnformatted('BeamNG')
    if opened then im.TableSetColumnIndex(2) else im.SameLine() end
    im.TextUnformatted(v.model)
    if opened then im.TableSetColumnIndex(3) else im.SameLine() end
    im.TextUnformatted('N/A')
    if opened then im.TableSetColumnIndex(4) else im.SameLine() end
    local player=owners['native:'..v.id]
    if im.SmallButton((player~=nil and ('Controlling (P'..(player+1)..')') or v.selected and not selected and 'Controlling' or 'Control')..'##nativeControl'..v.id) then
      local ok,reason=envTraffic.nativeVehicleControl(v.id)
      if not ok then log('E','EnvTrafficUI','BeamNG control: '..tostring(reason)) end
    end
    im.SameLine()
    if im.SmallButton('Repair##nativeRepair'..v.id) then
      local ok,reason=envTraffic.nativeVehicleRepair(v.id)
      if not ok then log('E','EnvTrafficUI','BeamNG repair: '..tostring(reason)) end
    end
    im.SameLine()
    if im.SmallButton('Respawn##nativeReset'..v.id) then
      local ok,reason=envTraffic.nativeVehicleReset(v.id)
      if not ok then log('E','EnvTrafficUI','BeamNG reset: '..tostring(reason)) end
    end
    if opened then im.TableSetColumnIndex(5) else im.SameLine() end
    if im.SmallButton('Delete##nativeDelete'..v.id) then
      local ok,reason=envTraffic.nativeVehicleDelete(v.id)
      if not ok then log('E','EnvTrafficUI','BeamNG delete: '..tostring(reason)) end
    end
  end
  if opened then im.EndTable() end
end

return M
