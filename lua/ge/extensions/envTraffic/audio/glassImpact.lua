-- Glass audio and authored windscreen damage; contact impulses remain physics-owned.
local M={}
local sounds=require('envTraffic/audio/collisionSfx')
local geometry=require('envTraffic/diagnostics/damageSensors')
local native=require('envTraffic/presentation/hybridNative')
local tuning=require('envTraffic/config/damagedPartsSettings')
local sqrt,abs=math.sqrt,math.abs
local function valid(x) return type(x)=='number' and x==x and abs(x)<1e7 end
local function dimensions(car)
  local d=car.vehicleDef or {}
  return car.halfWidth or d.halfWidth or 0,
    car.halfHeight or d.halfHeight or 0,
    car.frontExtent or d.frontExtent or 0,
    car.rearExtent or d.rearExtent or 0
end
local function windowKey(id)
  if id=='windscreen' or id=='windshield' then return 'windshield' end
  if id=='rear_windscreen' or id=='rear_window' then return 'rear_glass' end
  return id
end
local function windscreenPart(car)
  local h=car.vehicleDef and car.vehicleDef.hybrid
  local parts=h and h.damageParts
  return parts and (parts.windscreen and 'windscreen' or parts.windshield and 'windshield')
end
local function canBreakVisual(car)
  local id=windscreenPart(car)
  if id and car.nativeComponents and car._hybridDamage and not car._hybridDamage[id] then return id end
  return nil
end
local function breakVisual(car)
  local id=canBreakVisual(car)
  if not id then return false end
  return native.setDamage(car,id,true)==true
end
local function broken(car,key,point,impulse,speed,visualAuthorized)
  local visualChanged=visualAuthorized and key=='windshield' and breakVisual(car) or false
  local panes=car._envGlassBroken
  if not panes then panes={};car._envGlassBroken=panes end
  if panes[key] then return visualChanged end
  panes[key]=true
  if point then sounds.glass(key,point.x,point.y,point.z,impulse,speed) end
  return true
end
function M.onPartDamage(car,pose,sensor,id,offset,impulse,speed)
  if not car or not pose or type(id)~='string' then return false end
  local key=windowKey(id)
  if key~='windshield' and key~='rear_glass' and
      key~='door_lf' and key~='door_rf' and key~='door_lr' and key~='door_rr' then return false end
  local entry=sensor and sensor.parts and sensor.parts[id]
  local h=car.vehicleDef and car.vehicleDef.hybrid or {}
  local hinge=(h.closureHinges or h.doorHinges or {})[id]
  local box=entry and geometry.worldBox(entry,hinge,0,pose,offset,false)
  local p=box and box.center
  if p then
    p={x=p.x+pose.up.x*0.35,y=p.y+pose.up.y*0.35,z=p.z+pose.up.z*0.35}
  else
    local halfW,halfH,front,rear=dimensions(car)
    local sx=(key=='windshield' or key=='rear_glass') and 0
      or (id:find('_l',1,true) and -1 or 1)
    local sy=key=='windshield' and front*0.55
      or (key=='rear_glass' and -rear*0.55 or (id:sub(-1)=='f' and front*0.34 or -rear*0.5))
    p={x=pose.pos.x+pose.right.x*sx*halfW+pose.forward.x*sy+pose.up.x*halfH*0.75,
       y=pose.pos.y+pose.right.y*sx*halfW+pose.forward.y*sy+pose.up.y*halfH*0.75,
       z=pose.pos.z+pose.right.z*sx*halfW+pose.forward.z*sy+pose.up.z*halfH*0.75}
  end
  return broken(car,key,p,impulse,speed,false)
end
function M.onBodyContacts(car,pose,contacts,now,visualAuthorized)
  if not car or not pose or not contacts then return 0 end
  local hw,hh,front,rear=dimensions(car)
  if hw<0.3 or hh<0.35 or front<0.4 or rear<0.4 then return 0 end
  local p=pose.pos
  local cfg=tuning.get()
  local panes=car._envGlassBroken or {}
  local count=0
  local frontal=nil
  local visualEligible=visualAuthorized==true and canBreakVisual(car)
  for i=1,math.min(#contacts,16) do
    local c=contacts[i]
    local x,y,z,ix,iy,iz,speed=c[1],c[2],c[3],c[4],c[5],c[6],c[7]
    if valid(x) and valid(y) and valid(z) and valid(ix) and valid(iy) and valid(iz) and valid(speed) then
      local impulse=sqrt(ix*ix+iy*iy+iz*iz)
      local dx,dy,dz=x-p.x,y-p.y,z-p.z
      local forward=dx*pose.forward.x+dy*pose.forward.y+dz*pose.forward.z
      local lateral=dx*pose.right.x+dy*pose.right.y+dz*pose.right.z
      local high=dx*pose.up.x+dy*pose.up.y+dz*pose.up.z
      if visualEligible and impulse>=cfg.windshieldFrontalImpulseNs
          and speed>=cfg.windshieldFrontalSpeed and forward>=front*0.38
          and forward<=front*1.4 and abs(lateral)<=hw*1.40
          and high>=-hh*0.78 and high<=hh*1.35 and c[8]~=1
          and (not frontal or impulse>frontal.impulse) then
        frontal={impulse=impulse,speed=speed}
      end
      if impulse>=cfg.windshieldImpulseNs and speed>=cfg.windshieldSpeed then
        local key
        if abs(lateral)<hw*1.05 and
            (high>=hh*0.05 or (impulse>=cfg.windshieldImpulseNs*1.8 and high>=-hh*0.50)) then
          if forward>=front*0.44 then key='windshield'
          elseif forward<=-rear*0.53 then key='rear_glass' end
        end
        if key and (not panes[key] or (key=='windshield' and visualAuthorized==true and canBreakVisual(car))) then
          local sy=key=='windshield' and front*0.55 or -rear*0.55
          local point={x=p.x+pose.forward.x*sy+pose.up.x*hh*0.78,
            y=p.y+pose.forward.y*sy+pose.up.y*hh*0.78,
            z=p.z+pose.forward.z*sy+pose.up.z*hh*0.78}
          if broken(car,key,point,impulse,speed,visualAuthorized) then count=count+1 end
          panes=car._envGlassBroken
        end
      end
    end
  end
  if frontal and canBreakVisual(car) and cfg.windshieldFrontalChance>0 then
    local t=tonumber(now) or sounds.elapsed()
    local last=car._envWindshieldFrontalLastAt
    car._envWindshieldFrontalLastAt=t
    if not last or t-last>0.65 then
      if math.random()<cfg.windshieldFrontalChance then
        local point={x=p.x+pose.forward.x*front*0.55+pose.up.x*hh*0.78,
          y=p.y+pose.forward.y*front*0.55+pose.up.y*hh*0.78,
          z=p.z+pose.forward.z*front*0.55+pose.up.z*hh*0.78}
        if broken(car,'windshield',point,frontal.impulse,frontal.speed,true) then count=count+1 end
      end
    end
  end
  return count
end
function M.reset(car)
  if car then car._envGlassBroken=nil;car._envWindshieldFrontalLastAt=nil end
end
function M.snapshot(car)
  local p=car and car._envGlassBroken or {}
  local n=0
  for _ in pairs(p) do n=n+1 end
  local part=car and windscreenPart(car)
  return {broken=n,panes=p,windshieldDamaged=part and car._hybridDamage and car._hybridDamage[part]==true or false,
    windshieldVisualSupported=part~=nil}
end
return M
