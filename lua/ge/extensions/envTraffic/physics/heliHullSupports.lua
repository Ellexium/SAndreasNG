-- Four invisible ground-contact points for helicopters without wheel meshes.
-- DFF mesh coordinates are BeamNG local; the manual collision solver uses
-- Rockstar local X/Y, so the derived point centers invert those two axes.
local M={}
local dae=require('envTraffic/presentation/daeVisual')
local wheels=require('envTraffic/physics/heliWheelGeometry')
local abs,min,max=math.abs,math.min,math.max
local function rotor(name)
  local s=tostring(name or ''):lower()
  return s:find('rotor',1,true)~=nil or s:find('propell',1,true)~=nil
end
local function finite(x)
  return type(x)=='number' and x==x and abs(x)<10000
end
-- For tiny wheel-less aircraft, Rockstar wheel dummies can mark distinct rear
-- contact assemblies even if the exported DFF contains no rendered tire mesh.
-- Do not interpret the dummies as wheels: only use their XY as search anchors
-- and require corroborating nearby chassis geometry for the contact height.
local function meshGuidedRearSupport(verts, hints, width, length, lo, radius)
  local meta=((hints or {}).descriptor or {}).wheels
  local entries=meta and meta.uniqueContactPoints
  if type(entries)~='table' then return nil end
  local anchors={}
  for _,entry in ipairs(entries) do
    local p=entry.position
    if type(p)=='table' and finite(p[1]) and finite(p[2]) and finite(p[3]) then
      for _,corner in ipairs(entry.corners or {}) do
        if (corner=='RL' or corner=='RR' or corner=='FL' or corner=='FR') and not anchors[corner] then
          anchors[corner]={x=p[1],y=p[2],z=p[3]}
        end
      end
    end
  end
  local fl,fr,rl,rr=anchors.FL,anchors.FR,anchors.RL,anchors.RR
  if not (fl and fr and rl and rr) then return nil end
  -- This mode targets genuinely compact four-contact models. Require a real
  -- fore/aft separation, matching pairs, and enough room to distinguish sides.
  local frontY=(fl.y+fr.y)*.5
  local rearY=(rl.y+rr.y)*.5
  if rearY-frontY<.18 or abs(rl.y-rr.y)>.15 or abs(fl.y-fr.y)>.15
      or abs(rl.x-rr.x)<.09 or abs(fl.x-fr.x)<.15 then return nil end
  local reach=max(.14,min(.32,width*.24))
  local function locate(a)
    local best,score=nil,math.huge
    for _,v in ipairs(verts) do
      local dx,dy=v.x-a.x,v.y-a.y
      local xy=dx*dx+dy*dy
      local dz=v.z-a.z
      if xy<=reach*reach and abs(dz)<.22 then
        -- Weight 3D proximity, not global minimum Z. A rear contact must be
        -- allowed to sit above the lowest point of the nose/front assembly.
        local merit=xy+.25*dz*dz
        if merit<score then best=v;score=merit end
      end
    end
    if not best then return nil end
    -- Keep the authored dummy XY, while taking the supported height from the
    -- real mesh. This avoids snapping the pair together onto one central
    -- vertex (common on RC tail assemblies).
    return {-a.x,-a.y,best.z+radius,radius,owner=best.owner,ownerKey=best.ownerKey},math.sqrt(score)
  end
  local left,ld=locate(rl)
  local right,rd=locate(rr)
  if not left or not right then return nil end
  -- Reject distant or implausible matches; use the original DFF underside
  -- heuristic whenever these constraints cannot be satisfied.
  if abs((left[3]-radius)-rl.z)>.16 or abs((right[3]-radius)-rr.z)>.16 then return nil end
  return {left,right}, {mode='dummy_guided_rear',rearMatchDistance={ld,rd},rearBottom={left[3]-radius,right[3]-radius}}
end

function M.fromAsset(asset, allowCompactAircraft, wheelHints)
  if not asset or not asset.dae then return nil,'no helicopter DAE' end
  local parsed=dae.getParts(asset.dae)
  if not parsed then return nil,'cannot load helicopter DAE' end
  local verts={}
  for _,part in ipairs(parsed.parts or {}) do
    if wheels.isWheelPart(part.name) then
      -- A source wheel mesh may have a bad radius, but is still real gear.
      for _,sm in ipairs(part.submeshes or {}) do
        if #(sm.verts or {})>0 then return nil,'visual_wheels' end
      end
    elseif not rotor(part.name) then
      for _,sm in ipairs(part.submeshes or {}) do
        for _,v in ipairs(sm.verts or {}) do
          if finite(v.x) and finite(v.y) and finite(v.z) then
            verts[#verts+1]={x=v.x,y=v.y,z=v.z,owner=part.name,ownerKey=part.name:lower()}
          end
        end
      end
    end
  end
  if #verts<12 then return nil,'insufficient non-rotor DFF vertices' end
  local lo,hi=math.huge,-math.huge
  for _,v in ipairs(verts) do lo=min(lo,v.z);hi=max(hi,v.z) end
  -- Choose a *contact* band starting at the true lowest DFF vertices.
  -- V457 ranked remote corner points more strongly than low Z, which let
  -- higher skid endpoints win and left the lowest rail geometry underground.
  -- Widen only if the lowest band does not span four useful support regions.
  local band,subset=.025,{}
  local width,length,xl,xh,yl,yh
  for trial=1,9 do
    subset={}
    xl,xh,yl,yh=math.huge,-math.huge,math.huge,-math.huge
    for _,v in ipairs(verts) do
      if v.z<=lo+band then
        subset[#subset+1]=v
        xl=min(xl,v.x);xh=max(xh,v.x)
        yl=min(yl,v.y);yh=max(yh,v.y)
      end
    end
    width,length=xh-xl,yh-yl
    if #subset>=8 and width>.2 and length>.3 then break end
    band=band*1.6
  end
  if #subset<8 or width<.15 or length<.2 then
    return nil,'no four-point lower hull support footprint'
  end
  local radius=min(.16,max(.065,min(width,length)*.065))
  local xm,ym=(xl+xh)*.5,(yl+yh)*.5
  local result={}
  -- Prefer the outer footprint *within the lowest viable height band*.
  -- All four support bottoms share the actual minimum DFF height. Thus a
  -- candidate vertex slightly higher than the lowest rail cannot force the
  -- body to descend below another part of its visible skid mesh.
  local quadrants={{-1,-1},{1,-1},{-1,1},{1,1}}
  for i,q in ipairs(quadrants) do
    local best,score=nil,-math.huge
    for _,v in ipairs(subset) do
      local nx=(v.x-xm)/width*2
      local ny=(v.y-ym)/length*2
      local merit=q[1]*nx+q[2]*ny - 2.0*(v.z-lo)/max(band,.001)
      if merit>score then best=v;score=merit end
    end
    if not best then return nil,'incomplete lower support footprint' end
    result[i]={-best.x,-best.y,lo+radius,radius,owner=best.owner,ownerKey=best.ownerKey}
  end
  local guidedMetrics=nil
  -- Never change helicopters or larger floatplanes. Preserve the original
  -- front pair and replace only the rear pair when genuine nearby DFF mesh
  -- corroborates both RC-aircraft rear dummy locations.
  if allowCompactAircraft and width<1.5 and length<1.5 then
    local guided,metrics=meshGuidedRearSupport(verts,wheelHints,width,length,lo,radius)
    if guided then
      result[3],result[4]=guided[1],guided[2]
      guidedMetrics=metrics
    end
  end
  -- Reject collapsed placements; a fabricated four-point suspension should
  -- not operate on a single antenna tip or a narrow spur.
  local function distance2(a,b)
    return (a[1]-b[1])^2+(a[2]-b[2])^2
  end
  -- Very small RC airplanes can have a genuine belly support footprint only
  -- centimetres long. The original helicopter guard (0.20 m fore/aft)
  -- incorrectly rejected that geometry. Keep the strict helicopter limits,
  -- and allow the compact exception only when the airplane caller opts in AND
  -- the underside span itself is small in both dimensions.
  local compact=allowCompactAircraft and width<1.5 and length<1.5
  local minSide=compact and .075 or .15
  local minLong=compact and .045 or .20
  if distance2(result[1],result[2])<minSide*minSide or
     distance2(result[3],result[4])<minSide*minSide or
     distance2(result[1],result[3])<minLong*minLong or
     distance2(result[2],result[4])<minLong*minLong then
    return nil,'lower hull contacts overlap'
  end
  return result,'hull_support', {bottom=lo,band=band,vertexCount=#subset,rearGeometry=guidedMetrics}
end
return M
