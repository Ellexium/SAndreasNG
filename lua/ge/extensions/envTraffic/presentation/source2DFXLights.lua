-- Original GTA SA DFF 2DFX emitters. One PointLight per effect, never a second
-- light for its corresponding RenderWare Omni frame. Presentation only.
-- This module owns no physics, vehicle selection, or material state.
local M={}
local sceneFolders=require('envTraffic/presentation/sceneFolders')
local timeOfDay=require('envTraffic/presentation/timeOfDay')
local lod=require('envTraffic/presentation/lod')
local TAG='EnvTraffic2DFX'
local slots={}
local lightPosition=vec3()
local serial=0
local MAX_LIGHTS=32
local MAX_VISIBLE_DISTANCE=200
local LUMENS=110 -- Small source corona with modest local illumination.
local ENABLE_FLARES=true
local FLARE_NAME='BNG_LightFlare_1'
local function finite(n)
  n=tonumber(n)
  if not n or n~=n or math.abs(n)>100000 then return nil end
  return n
end
local function safeDelete(obj)
  if obj then pcall(function() obj:delete() end) end
end
local function lightEnabled(obj,value)
  if obj then obj:setLightEnabled(value) end
end
local function positionValid(p)
  if type(p)~='table' or #p~=3 then return false end
  for i=1,3 do if not finite(p[i]) or math.abs(tonumber(p[i]))>250 then return false end end
  return true
end
local function clamp(n,lo,hi)
  return math.max(lo,math.min(hi,n))
end
local function field(obj,name,value)
  obj:setField(name,0,tostring(value))
end
local function create(owner,key,effect,index)
  if not positionValid(effect.position) then return nil end
  local rgba=effect.color
  if type(rgba)~='table' then return nil end
  local r,g,b,a=finite(rgba[1]),finite(rgba[2]),finite(rgba[3]),finite(rgba[4])
  if not r or not g or not b then return nil end
  a=a or 255
  local obj=createObject('PointLight')
  if not obj then log('W',TAG,'Could not create PointLight');return nil end
  serial=serial+1
  local name='envTraffic_2dfx_'..tostring(serial)
  local radius=clamp(finite(effect.pointlightRange) or 1,0.3,8)
  -- GTA's short pointlightRange is not its corona visibility distance.
  field(obj,'radius',radius)
  field(obj,'intensity',LUMENS)
  field(obj,'intensityUnit','lm')
  field(obj,'brightness',1)
  field(obj,'color',string.format('%.5f %.5f %.5f 1',clamp(r/255,0,1),clamp(g/255,0,1),clamp(b/255,0,1)))
  field(obj,'castShadows','0')
  field(obj,'sourceRadius','0.02')
  field(obj,'isEnabled','0')
  if ENABLE_FLARES then
    field(obj,'flareType',FLARE_NAME)
    field(obj,'flareScale',clamp((finite(effect.coronaSize) or 0.2)*1.7,0.12,1.2))
  end
  obj.canSave=false
  obj:registerObject(name)
  if owner and owner.group then sceneFolders.add(owner,'DFF2DFX',obj,'Lights')
  elseif scenetree and scenetree.MissionGroup then scenetree.MissionGroup:addObject(obj.obj) end
  lightEnabled(obj,false)
  return {obj=obj,p=effect.position,flags1=math.floor(finite(effect.flags1) or 0),
    flags2=math.floor(finite(effect.flags2) or 0),mode=math.floor(finite(effect.coronaShowMode) or 0),
    effectIndex=math.floor(finite(effect.effectIndex) or index-1),
    alpha=clamp(a/255,0,1),lit=false,level=0,
    far=clamp(finite(effect.coronaFarClip) or MAX_VISIBLE_DISTANCE,1,MAX_VISIBLE_DISTANCE)}
end
local function frameOffset(key)
  local s=tostring(key)
  local v=0
  for i=1,#s do v=(v*33+s:byte(i))%997 end
  return v
end
function M.prepare(key,definition,owner)
  M.release(key)
  local src=type(definition)=='table' and (definition.sourceEffects or
    (type(definition.descriptor)=='table' and definition.descriptor.sourceEffects))
  local effects=src and src.twoDFX
  if type(effects)~='table' or #effects==0 then return false end
  local lights={}
  for i,e in ipairs(effects) do
    if #lights>=MAX_LIGHTS then break end
    if type(e)=='table' and (e.effectType==0 or e.type=='light') then
      local light=create(owner,key,e,i)
      if light then lights[#lights+1]=light end
    end
  end
  if #lights==0 then return false end
  slots[key]={lights=lights,clock=0,seed=frameOffset(key),lit=false}
  return true
end
function M.release(key)
  local slot=slots[key]
  if not slot then return end
  slots[key]=nil
  for _,light in ipairs(slot.lights) do safeDelete(light.obj) end
end
function M.clearAll()
  local keys={}
  for key in pairs(slots) do keys[#keys+1]=key end
  for _,key in ipairs(keys) do M.release(key) end
end
local function levelFor(light,t,seed)
  local mode=light.mode
  local ms=math.floor(t*1000)
  local lit=1
  if mode==9 then return 0 end
  if mode==3 or mode==4 or mode==5 then
    local interval=mode==3 and 512 or (mode==4 and 1024 or 2048)
    local phaseOffset=light.effectIndex*(interval/4)
    -- In GTA SA, bit SET is the illuminated phase for these modes.
    lit=math.floor((ms+phaseOffset)/interval)%2==1 and 1 or 0
  elseif mode==11 then
    lit=(ms%10000)<5000 and 1 or 0
  elseif mode==12 or mode==13 then
    lit=(ms%10000)<6000 and 1 or 0
  elseif mode==1 or mode==2 then
    -- Source uses pseudorandom flashing. Deterministic noise avoids per-light RNG work.
    local randomSeed=seed*97+light.effectIndex*787
    -- GTA uses a timer-bit XOR against a per-effect random seed.
    local v=(math.floor(ms/32)+randomSeed)%4
    lit=(v~=0) and 1 or 0
  end
  -- Exported GTA SA BLINKING flags, often combined with default corona mode.
  local flags=light.flags2
  if flags%32>=16 then
    -- BLINKING3: full, half, then 62 dark GTA frames. Fixed 30 Hz equivalent
    -- keeps the historical 64-frame cadence independent of BeamNG render FPS.
    local frame=(math.floor(t*30)+seed*13+light.effectIndex*7)%64
    local blink=(frame==0 and 1 or (frame==1 and 0.5 or 0))
    lit=lit*blink
  elseif flags%16>=8 then
    local frame=(math.floor(t*30)+seed*13)%4
    lit=lit*(frame==0 and 1 or 0)
  end
  return lit
end
function M.update(key,pose,drop,dt,eligible,views,fallback)
  local slot=slots[key]
  if not slot then return end
  if type(dt)=='number' and dt>0 then slot.clock=slot.clock+math.min(dt,0.1) end
  -- Offscreen/frozen/dormant cars cannot publish lights. Skip all per-light
  -- clock-phase, time-of-day and visibility calculations; hide only lit ones.
  if eligible==false or not pose or not pose.pos or not pose.right or not pose.forward or not pose.up then
    if slot.lit then M.hide(key) end
    return
  end
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  local distSq=lod.nearestDistanceSquared(views,p,fallback) or 0
  local anyLit=false
  local seed=slot.seed
  local offset=drop or 0
  local night=timeOfDay.night
  for _,light in ipairs(slot.lights) do
    local flags1=light.flags1
    local day=flags1%64>=32
    local overnight=flags1%128>=64
    local todAllowed=(not day and not overnight) or (night and overnight) or (not night and day)
    local desired=0
    if todAllowed and distSq<=light.far*light.far then
      desired=levelFor(light,slot.clock,seed)*light.alpha
    end
    if desired>0 then
      -- Converter DAE-local axes are negated relative to the physics basis.
      anyLit=true
      local loc=light.p
      local x,y,z=loc[1],loc[2],loc[3]+offset
      local wx=p.x-r.x*x-f.x*y+u.x*z
      local wy=p.y-r.y*x-f.y*y+u.y*z
      local wz=p.z-r.z*x-f.z*y+u.z*z
      lightPosition:set(wx,wy,wz)
      light.obj:setPosition(lightPosition)
      if desired~=light.level then
        field(light.obj,'intensity',string.format('%.3f',LUMENS*desired))
        light.level=desired
      end
      if not light.lit then lightEnabled(light.obj,true);light.lit=true end
    elseif light.lit then
      lightEnabled(light.obj,false)
      light.lit=false
      light.level=0
    end
  end
  slot.lit=anyLit
end
function M.hide(key)
  local slot=slots[key]
  if not slot or not slot.lit then return end
  for _,light in ipairs(slot.lights) do
    if light.lit then lightEnabled(light.obj,false);light.lit=false;light.level=0 end
  end
  slot.lit=false
end
function M.getStatus()
  local vehicles,emitters,active=0,0,0
  for _,slot in pairs(slots) do
    vehicles=vehicles+1
    for _,light in ipairs(slot.lights) do emitters=emitters+1;if light.lit then active=active+1 end end
  end
  return {vehicles=vehicles,emitters=emitters,active=active,flare=ENABLE_FLARES}
end
function M._installStartupTiming(C)
  C.wrap(M,'prepare','presentation.source2DFXLights.prepare')
  C.wrap(M,'release','presentation.source2DFXLights.release')
end
return M
