-- V188 native traffic-light perception (5 Hz). No overtaking admission,
-- cycle skipping, path surveys or second traffic-signal graph.
local M={}
local intelligenceZone=require("envTraffic/traffic/intelligenceZone")
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local SCAN_SECONDS=0.20
local MAX_AHEAD=145
local PROTECTED_RED_METERS=68
local signals={}
local lastScan=-math.huge
local lastUpdate=-math.huge
local active=false
local resetEpoch=0
local function clamp(v,lo,hi) return max(lo,min(hi,v)) end
local function speed(actor)
  local v=actor and actor.state and actor.state.moveSpeed
  return v and sqrt((v.x or 0)^2+(v.y or 0)^2)*50 or 0
end
local function signalApi()
  return (extensions and extensions.core_trafficSignals) or core_trafficSignals
end
local function readSignals(now)
  if now-lastScan<SCAN_SECONDS then return end
  lastScan=now
  local api=signalApi()
  -- Do not activate signals ourselves: the level owns their lifecycle, as
  -- well as paused/disabled lights and any custom timing sequences.
  if not api or type(api.getData)~='function' then active=false;for i=#signals,1,-1 do signals[i]=nil end;return end
  local ok,data=pcall(api.getData)
  if not ok or type(data)~='table' or not data.loaded or not data.active then
    active=false;for i=#signals,1,-1 do signals[i]=nil end;return
  end
  active=true
  local n=0
  for _,s in ipairs(data.instances or {}) do
    if s.active and not s._invalid and s.pos and s.dir and type(s.getState)=='function' then
      local success,name,info=pcall(s.getState,s)
      if success then
        local dx,dy=s.dir.x or 0,s.dir.y or 0
        local len=sqrt(dx*dx+dy*dy)
        if len>0.5 then
          local action=info and info.action or 'none'
          -- Native action enumeration: stop = red, alert = yellow. Other
          -- controllers (stop signs, yield signs) are not traffic LIGHTS.
          if action~='briefStop' and action~='yield' and action~='slow' then
            n=n+1
            local out=signals[n] or {}
            out.id=s.id or s.name;out.name=s.name or tostring(s.id)
            out.x,out.y,out.z=s.pos.x,s.pos.y,s.pos.z or 0
            out.dx,out.dy=dx/len,dy/len
            out.radius=clamp((s.road and s.road.radius or 6)+2,8.5,17)
            out.action=(action=='stop' and 2 or action=='alert' and 1 or 0)
            out.state=name or 'none'
            signals[n]=out
          end
        end
      end
    end
  end
  for i=n+1,#signals do signals[i]=nil end
end

-- Search a bounded forward portion of the EXISTING authored lane route.
-- This refuses cross-street lights, overhead/underpass lights, and signals on
-- neighboring roads merely because their Euclidean distance is small.
local function upcomingSignal(car)
  local a=car.ai
  local path=a and a.path
  local p=car.state and car.state.pos
  if not p or not path or #path<2 or not a.routeIsRoad then return nil end
  local idx=clamp(math.floor(a.pathIndex or 2),2,#path)
  local bestI,bestT,bestDist=nil,0,math.huge
  for i=max(1,idx-8),min(#path-1,idx+7) do
    local v,w=path[i] and path[i].pos,path[i+1] and path[i+1].pos
    if v and w then
      local dx,dy=w.x-v.x,w.y-v.y
      local d2=dx*dx+dy*dy
      if d2>0.1 then
        local t=clamp(((p.x-v.x)*dx+(p.y-v.y)*dy)/d2,0,1)
        local x,y=v.x+dx*t,v.y+dy*t
        local dd=(p.x-x)^2+(p.y-y)^2
        if dd<bestDist then bestI,bestT,bestDist=i,t,dd end
      end
    end
  end
  if not bestI or bestDist>14*14 then return nil end
  -- Broadphase BEFORE searching route segments. Urban levels may have many
  -- light instances, but only a handful lie within one car's next 145m.
  local candidates=car._signalCandidates
  if not candidates then candidates={};car._signalCandidates=candidates end
  local candidateCount=0
  for _,sig in ipairs(signals) do
    local dx,dy=sig.x-p.x,sig.y-p.y
    if dx*dx+dy*dy<(MAX_AHEAD+12)^2 and abs(sig.z-p.z)<9 then
      candidateCount=candidateCount+1
      candidates[candidateCount]=sig
    end
  end
  for i=candidateCount+1,#candidates do candidates[i]=nil end
  local bestSignal,bestDistance=nil,MAX_AHEAD+1
  local elapsed=0
  for i=bestI,min(#path-1,bestI+25) do
    local v,w=path[i].pos,path[i+1].pos
    if v and w then
      local vx,vy=w.x-v.x,w.y-v.y
      local len=sqrt(vx*vx+vy*vy)
      if len>0.25 then
        local startT=i==bestI and bestT or 0
        local ux,uy=vx/len,vy/len
        for _,sig in ipairs(candidates) do
          if abs(sig.z-(v.z+w.z)*0.5)<6.5 and ux*sig.dx+uy*sig.dy>0.72 then
            local cx,cy=sig.x-v.x,sig.y-v.y
            local t=clamp((cx*vx+cy*vy)/(len*len),0,1)
            local offX,offY=cx-vx*t,cy-vy*t
            if offX*offX+offY*offY<sig.radius*sig.radius then
              local d=elapsed+(t-startT)*len
              if d>=-3.5 and d<bestDistance then bestDistance=d;bestSignal=sig end
            end
          end
        end
        elapsed=elapsed+len*(1-startT)
        if elapsed>MAX_AHEAD then break end
      end
    end
  end
  return bestSignal,bestDistance
end
local function manualAtSignal(c)
  -- Manual EnvTraffic cars may have left their stale AI route. They remain
  -- visible to queue perception if genuinely waiting at an authored light.
  local s=c.state
  if not s or not s.pos then return nil end
  local best,dist=nil,math.huge
  for _,sig in ipairs(signals) do
    local dx,dy=sig.x-s.pos.x,sig.y-s.pos.y
    local along=dx*sig.dx+dy*sig.dy
    local lateral=abs(dx*sig.dy-dy*sig.dx)
    local heading=s.forward and ((s.forward.x or 0)*sig.dx+(s.forward.y or 0)*sig.dy) or 0
    if along>=0 and along<25 and along<dist and lateral<sig.radius and heading>0.72
        and abs(sig.z-(s.pos.z or 0))<6.5 then
      best,dist=sig,along
    end
  end
  return best,dist
end

function M.reset()
  lastScan=-math.huge;lastUpdate=-math.huge
  signals={};active=false
end
function M.update(cars,now)
  if now-lastUpdate<SCAN_SECONDS then return end
  lastUpdate=now
  local eligible=intelligenceZone.update(cars)
  readSignals(now)
  for _,car in ipairs(cars) do
    if not car.parkedStatus and not car.dormant and car._intelligenceNearby then
      car.signal=nil;car.signalQueued=false;car.signalProtected=false
      car.signalControl=nil
      local sig,routeDist
      if active and car.state then
        if car.manualControlled then sig,routeDist=manualAtSignal(car)
        else sig,routeDist=upcomingSignal(car) end
      end
      if sig then
        local p=car.state.pos
        local dx,dy=sig.x-p.x,sig.y-p.y
        local stopDist=dx*sig.dx+dy*sig.dy-(car.frontExtent or 2.2)
        if stopDist>-1.2 and routeDist<MAX_AHEAD then
          local row=car._signalRow
          if not row then row={};car._signalRow=row end
          row.id,row.name,row.state=sig.id,sig.name,sig.state
          row.x,row.y,row.z,row.dx,row.dy=sig.x,sig.y,sig.z,sig.dx,sig.dy
          row.action,row.distance,row.routeDistance=sig.action,stopDist,routeDist
          car.signal=row
          if not car.manualControlled and not car.paused then
            local action=sig.action
            -- Do not brake impossibly late at yellow. The signal's real
            -- action is authoritative; no arbitrary impatience red bypass.
            if action==1 and stopDist<max(2.0,speed(car)^2/7.0+1.1) then
              action=0
            end
            if action>0 then
              local control=car._signalControlRow
              if not control then control={};car._signalControlRow=control end
              control.x,control.y,control.dx,control.dy,control.action=sig.x,sig.y,sig.dx,sig.dy,action
              car.signalControl=control
              car.signalProtected=stopDist<68
              car.signalQueued=car.signalProtected and speed(car)<0.75
            end
          end
        end
      end
      if car.ai then car.ai.signalControl=car.signalControl end
    end
  end
  return eligible
end
function M.getStatus()
  return {active=active,signalCount=#signals,version=188}
end
return M
