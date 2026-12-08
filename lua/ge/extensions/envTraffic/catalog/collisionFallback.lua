-- Resolve missing car collision at catalog refresh, never in the physics loop.
local M={}
local abs,ln,min,max,ceil=math.abs,math.log,math.min,math.max,math.ceil

local function matchScore(target,donor)
  local t,d=target.bounds,donor.bounds
  local sx=(t[4]-t[1])/(d[4]-d[1])
  local sy=(t[5]-t[2])/(d[5]-d[2])
  local sz=(t[6]-t[3])/(d[6]-d[3])
  local score=0.36*abs(ln(sx))+0.44*abs(ln(sy))+0.20*abs(ln(sz))
  local within=sx>=0.65 and sx<=1.55 and sy>=0.65 and sy<=1.55 and sz>=0.65 and sz<=1.55
  local tier=within and (score<=0.23 and 0 or 1) or 2
  if target.category~='uncategorized' and target.category~=donor.category then score=score+0.05 end
  return tier,score,sx,sy,sz
end

-- Physical support uses the full sphere radius and face vertices, not the
-- donor's visual bounding box. Fit that actual envelope in physics-local space.
local function collisionBounds(original)
  local b={math.huge,math.huge,math.huge,-math.huge,-math.huge,-math.huge}
  for _,sp in ipairs(original.spheres) do
    for axis=1,3 do
      b[axis]=min(b[axis],sp[axis]-sp[4])
      b[axis+3]=max(b[axis+3],sp[axis]+sp[4])
    end
  end
  for _,face in ipairs(original.faces) do
    for v=1,9,3 do
      for axis=1,3 do
        local n=face[v+axis-1]
        b[axis]=min(b[axis],n)
        b[axis+3]=max(b[axis+3],n)
      end
    end
  end
  return b
end

function M.adapt(plan,original)
  local row=plan.target
  local def,b=row.def,row.bounds
  local floor=max(b[3],-def.chassisBottomExtent)
  -- The chassis may touch ground under suspension compression, but borrowed
  -- geometry must not support it above the nominal tire tread at rest.
  for i,w in ipairs(def.wheels) do floor=max(floor,w.z-def.radii[i]+0.12) end
  if floor>=b[6] then return nil,'No chassis volume above wheel-clearance floor: '..def.model end
  local t={b[1],b[2],floor,b[4],b[5],b[6]}
  if not original then return M.fromBounds(t) end
  local d=collisionBounds(original)
  local sx=(t[4]-t[1])/(d[4]-d[1])
  local sy=(t[5]-t[2])/(d[5]-d[2])
  local sz=(t[6]-t[3])/(d[6]-d[3])
  local ox=t[1]-d[1]*sx
  local oy=t[2]-d[2]*sy
  local oz=t[3]-d[3]*sz
  local spheres,faces={},{}
  -- An anisotropically transformed sphere is an ellipsoid; use its inscribed
  -- sphere so no borrowed primitive can protrude beyond the fitted envelope.
  local radiusScale=min(sx,sy,sz)
  for i,sp in ipairs(original.spheres) do
    spheres[i]={sp[1]*sx+ox,sp[2]*sy+oy,sp[3]*sz+oz,sp[4]*radiusScale}
  end
  for i,face in ipairs(original.faces) do
    faces[i]={}
    for v=1,9,3 do
      faces[i][v]=face[v]*sx+ox
      faces[i][v+1]=face[v+1]*sy+oy
      faces[i][v+2]=face[v+2]*sz+oz
    end
  end
  local donor=plan.donor.def.model
  log('I','EnvTrafficCatalog',string.format('%s: fitted COL from %s (scale %.3f, %.3f, %.3f; radius %.3f; chassis Z %.3f..%.3f)',def.model,donor,sx,sy,sz,radiusScale,t[3],t[6]))
  return {spheres=spheres,faces=faces,source='catalog_col_fallback',donorModel=donor}
end

-- Only used when the entire installed car catalog lacks authored spheres.
function M.fromBounds(bounds)
  local dx,dy,dz=bounds[4]-bounds[1],bounds[5]-bounds[2],bounds[6]-bounds[3]
  local radius=min(dx,dy,dz)*0.5
  local nx,ny,nz=min(4,ceil(dx/(2*radius))),min(12,ceil(dy/(2*radius))),min(2,ceil(dz/(2*radius)))
  local spheres={}
  for x=1,nx do
    for y=1,ny do
      for z=1,nz do
        spheres[#spheres+1]={bounds[1]+radius+(dx-2*radius)*(nx==1 and 0.5 or (x-1)/(nx-1)),
          bounds[2]+radius+(dy-2*radius)*(ny==1 and 0.5 or (y-1)/(ny-1)),
          bounds[3]+radius+(dz-2*radius)*(nz==1 and 0.5 or (z-1)/(nz-1)),radius}
      end
    end
  end
  return {spheres=spheres,faces={},source='catalog_bounds_collision'}
end

function M.plan(rows)
  local donors={}
  for _,row in ipairs(rows) do
    row.category=row.def.category:lower()
    if row.authored then donors[#donors+1]=row end
  end
  local plans={}
  for _,row in ipairs(rows) do
    local def=row.def
    local plan={target=row}
    plans[def]=plan
    if not row.authored then
      local best,bestTier,bestScore,bx,by,bz=nil,math.huge,math.huge
      for _,candidate in ipairs(donors) do
        local tier,score,sx,sy,sz=matchScore(row,candidate)
        if tier<bestTier or (tier==bestTier and (score<bestScore or (score==bestScore and candidate.def.model<best.def.model))) then
          best,bestTier,bestScore,bx,by,bz=candidate,tier,score,sx,sy,sz
        end
      end
      if best then
        plan.donor=best
        log('I','EnvTrafficCatalog',string.format('%s: selected COL donor %s (visual scale %.3f, %.3f, %.3f; fit tier %d)',def.model,best.def.model,bx,by,bz,bestTier+1))
      else
        log('W','EnvTrafficCatalog',def.model..': no authored car COL in catalog; using bounds-derived spheres')
      end
    end
  end
  return plans
end
return M
