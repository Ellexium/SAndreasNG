-- Native paint projection; never writes logical vehicle state.
local M={}
local nativeVehicles=require('envTraffic/manual/nativeVehicles')
local fields={metallicFactor='metallic',roughnessFactor='roughness',clearCoatFactor='clearcoat',clearCoatRoughnessFactor='clearcoatRoughness'}
local defaults={metallic=0,roughness=.5,clearcoat=0,clearcoatRoughness=0}
local original,originalId,originalVehicle
function M.clear() original=nil;originalId=nil;originalVehicle=nil end
local function paints(id)
  local data=core_vehicle_manager.getVehicleData(id)
  return data and data.config and data.config.paints
end
local function snapshot(id,v)
  local rows={}
  local current=paints(id) or {}
  for i=1,3 do
    local p=current[i]
    local c=p and p.baseColor
    if c then
      local row={color={},finish={}}
      for j,k in ipairs({'x','y','z'}) do row.color[j]=math.floor(math.max(0,math.min(1,c[j] or c[k]))*255+.5) end
      for k,key in pairs(fields) do row.finish[k]=p[key] or defaults[key] end
      rows[i]=row
    end
  end
  if originalId~=id or originalVehicle~=v or not original then original=rows;originalId=id;originalVehicle=v end
  return rows
end
function M.read(id,v,section)
  local rows=snapshot(id,v)
  if section~='' and section~='color' and section~='paint' then section='color' end
  local result={available=true,native=true,actor='native:'..id,model=v:getJBeamFilename(),name=nativeVehicles.displayName(v:getJBeamFilename()),section=section,sections={color=true,paint=true}}
  local p={paintSlots={},colors={},originalColors={},finishes={},originalFinishes={},paintJobs={}}
  for i=1,3 do
    local row=rows[i]
    p.colors[i]=row and row.color or {255,255,255}
    p.originalColors[i]=original[i] and original[i].color or p.colors[i]
    p.finishes[i]=row and row.finish or {}
    p.originalFinishes[i]=original[i] and original[i].finish or p.finishes[i]
    if row then p.paintSlots[#p.paintSlots+1]=i end
  end
  result.paint=p
  return result
end
local function valid(n,max) return type(n)=='number' and n==n and n>=0 and n<=max end
local function apply(id,v,action,p)
  if action=='openNativeConfig' then
    local result=ui_router.navigate('pause.vehicle.configurationcombined:pause-tab-combined-parts')
    return result and result.success==true,'Native configuration navigation declined'
  end
  if type(p)~='table' then return false,'Invalid request' end
  snapshot(id,v)
  local slot=p.slot
  if not valid(slot,3) or slot<1 or slot%1~=0 then return false,'Invalid paint slot' end
  local current=paints(id)
  local old=current and current[slot]
  if not old or not old.baseColor then return false,'Paint slot unavailable' end
  local c=old.baseColor
  local base={x=c[1] or c.x,y=c[2] or c.y,z=c[3] or c.z,w=c[4] or c.w or 1}
  local values={old.metallic or defaults.metallic,old.roughness or defaults.roughness,old.clearcoat or defaults.clearcoat,old.clearcoatRoughness or defaults.clearcoatRoughness}
  if action=='paintColor' then
    if type(p.value)~='table' or #p.value~=3 then return false,'Invalid color' end
    for i=1,3 do if not valid(p.value[i],255) then return false,'Invalid color' end end
    base.x=p.value[1]/255;base.y=p.value[2]/255;base.z=p.value[3]/255
  elseif action=='paintFinish' or action=='resetPaintFinish' then
    local index
    for i,k in ipairs({'metallicFactor','roughnessFactor','clearCoatFactor','clearCoatRoughnessFactor'}) do if k==p.id then index=i end end
    if not index then return false,'Invalid finish field' end
    local value=p.value
    if action=='resetPaintFinish' then value=original[slot] and original[slot].finish[p.id] end
    if not valid(value,1) then return false,'Invalid finish value' end
    values[index]=value
  else return false,'Unsupported native paint action' end
  local created=createVehiclePaint(base,values)
  core_vehicle_manager.liveUpdateVehicleColors(id,v,slot,created)
  current[slot]=created
  return true
end
function M.action(id,v,action,payload)
  local success,ok,reason=xpcall(function() return apply(id,v,action,payload) end,debug.traceback)
  if not success then log('E','EnvTraffic.NativePaintView',ok);return {ok=false,reason='Native paint update failed'} end
  return {ok=ok==true,reason=not ok and reason or nil}
end
return M
