-- Explosion-only force accounting. Limits apply to the summed blast load,
-- not the independent contact/crumpling actuators.
local M={}
local structure=require("atlasShared/explosionStructure")
local structuralProtection=require("atlasShared/structuralProtection")
local min,sqrt,max=math.min,math.sqrt,math.max
local nodes,links,clock,stamp,stats
function M.reset()
  nodes,links,clock,stamp={},nil,0,0
  stats={limitedNodeSteps=0,peakRequestedN=0,peakSubmittedN=0,peakRequestedAccel=0,peakSubmittedAccel=0}
end
M.reset()
local function build()
  links={}
  for _,b in pairs(v.data.beams) do
    local k=b.beamSpring
    if type(k)=='number' and k>0 and k<math.huge then
      local a,c=b.id1,b.id2
      if a and c and a~=c then
        local link={cid=b.cid,k=k}
        local la,lc=links[a],links[c]
        if not la then la={};links[a]=la end
        if not lc then lc={};links[c]=lc end
        la[#la+1]=link;lc[#lc+1]=link
      end
    end
  end
end
function M.prepare(data)
  if not links then build() end
  local auxiliary=structuralProtection.get()
  local detached=data.detachedExplosion or data.propPulse
  local function receiver(cid)
    local p=nodes[cid]
    if not p then p={stamp=-1,last=-math.huge,used=0};nodes[cid]=p end
    local m=obj:getNodeMass(cid)
    local cap=auxiliary[cid] and 0 or 3000*m
    if not detached then
      local adjacent=links[cid]
      local stiffness=0
      if adjacent then
        for _,b in ipairs(adjacent) do
          if not obj:beamIsBroken(b.cid) then stiffness=stiffness+b.k end
        end
      end
      -- Nominal 3 cm elastic-load scale, not a reconstructed failure threshold.
      -- A loose node still receives a bounded, mass-appropriate blast load.
      if stiffness>0 then cap=min(cap,stiffness*.03) end
    end
    p.mass,p.cap,p.gain=m,cap,detached and 18 or 30
  end
  for _,p in ipairs(data.patch) do receiver(p.cid) end
  if data.balancing then for _,p in ipairs(data.balancing) do receiver(p.cid) end end
end
function M.begin(dt)
  clock=clock+dt;stamp=stamp+1
end
function M.add(cid,x,y,z)
  local p=nodes[cid]
  if p.stamp~=stamp then
    p.stamp,p.x,p.y,p.z=stamp,x,y,z
  else
    p.x,p.y,p.z=p.x+x,p.y+y,p.z+z
  end
end
function M.limit(cid,x,y,z,dt)
  local p=nodes[cid]
  if not p or p.stamp~=stamp then return x,y,z end
  if clock-p.last>.15 then p.used=0 end
  p.last=clock
  local fx,fy,fz=p.x,p.y,p.z
  local mag=sqrt(fx*fx+fy*fy+fz*fz)
  if mag==0 then return x,y,z end
  local limit=min(mag,p.cap,max(0,p.gain-p.used)*p.mass/dt)
  if p.mass>0 then
    p.used=p.used+limit*dt/p.mass
    stats.peakRequestedAccel=max(stats.peakRequestedAccel,mag/p.mass)
    stats.peakSubmittedAccel=max(stats.peakSubmittedAccel,limit/p.mass)
  end
  stats.peakRequestedN=max(stats.peakRequestedN,mag)
  stats.peakSubmittedN=max(stats.peakSubmittedN,limit)
  if limit<mag then
    stats.limitedNodeSteps=stats.limitedNodeSteps+1
    local scale=1-limit/mag
    return x-fx*scale,y-fy*scale,z-fz*scale
  end
  return x,y,z
end
function M.status()
  local s=structure.status()
  return {detachedGroups=s.detachedGroups,protectedIslands=s.protectedIslands,protectedGroups=s.protectedGroups,limitedNodeSteps=stats.limitedNodeSteps,peakRequestedN=stats.peakRequestedN,
    peakSubmittedN=stats.peakSubmittedN,peakRequestedAccel=stats.peakRequestedAccel,
    peakSubmittedAccel=stats.peakSubmittedAccel}
end
return M
