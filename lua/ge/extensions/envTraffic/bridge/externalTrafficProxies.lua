-- Read-only AI neighbor footprints for existing Atlas and GELua collision bodies.
-- No new geometry sampling, physics body creation, or player control ownership.
local M={}
local oppositeFacing=require("envTraffic/ai/laneFacing")
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local function extents(sample,primitives,kind)
  local p,r,f,u=sample.pos,sample.right,sample.forward,sample.up
  if not p or not r or not f or not u or not primitives then return nil end
  local xmin,xmax,ymin,ymax,zmin,zmax
  local function include(cx,cy,cz,hx,hy,hz)
    if not cx then return end
    local ex,ey,ez
    if kind=='box' then
      ex,ey,ez=hx,hy,hz
    else ex,ey,ez=hx,hx,hx end
    xmin=min(xmin or (cx-ex),cx-ex);xmax=max(xmax or (cx+ex),cx+ex)
    ymin=min(ymin or (cy-ey),cy-ey);ymax=max(ymax or (cy+ey),cy+ey)
    zmin=min(zmin or (cz-ez),cz-ez);zmax=max(zmax or (cz+ez),cz+ez)
  end
  for i=1,#primitives do
    local b=primitives[i]
    if kind=='box' then
      -- Atlas boxes are local to the native body; their axes rotate with it.
      local cx,cy,cz=b[1],b[2],b[3]
      local hx,hy,hz=b[4],b[5],b[6]
      if cx and cy and cz and hx and hy and hz then
        local wx=p.x+r.x*cx+f.x*cy+u.x*cz
        local wy=p.y+r.y*cx+f.y*cy+u.y*cz
        local wz=p.z+r.z*cx+f.z*cy+u.z*cz
        local dx,dy,dz=wx-p.x,wy-p.y,wz-p.z
        include(dx*r.x+dy*r.y+dz*r.z,dx*f.x+dy*f.y+dz*f.z,
          dx*u.x+dy*u.y+dz*u.z,hx,hy,hz)
      end
    else
      local cx,cy,cz,rad=b[1],b[2],b[3],b[4]
      if cx and cy and cz and rad and rad>0 then include(cx,cy,cz,rad,rad,rad) end
    end
  end
  if not xmin or xmax-xmin<0.1 or ymax-ymin<0.1 then return nil end
  return {left=xmin,right=xmax,rear=ymin,front=ymax,bottom=zmin,top=zmax}
end
-- Bounding axis projections are calculated in the *vehicle-local* frame.
-- For pitched vehicles expand projected half extents using dot products with
-- their (orthogonal) basis; no horizontal surface can be invented in midair.
local function makeRow(id,s,shape,kind)
  if not s or not s.pos or not s.forward or not s.right or not s.up then return nil end
  local bounds=extents(s,shape,kind)
  if not bounds then return nil end
  local cx=(bounds.left+bounds.right)*0.5
  local cy=(bounds.front+bounds.rear)*0.5
  local cz=(bounds.bottom+bounds.top)*0.5
  local p,r,f,u=s.pos,s.right,s.forward,s.up
  local x=p.x+r.x*cx+f.x*cy+u.x*cz
  local y=p.y+r.y*cx+f.y*cy+u.y*cz
  local z=p.z+r.z*cx+f.z*cy+u.z*cz
  local width=max(0.2,(bounds.right-bounds.left)*0.5)
  local front=max(0.2,(bounds.front-bounds.rear)*0.5)
  local height=max(0.2,(bounds.top-bounds.bottom)*0.5)
  -- Vertical span in world space: a rolled car or pitched aircraft projects
  -- its local length/width into height, not only its local Z thickness.
  height=abs(r.z)*width+abs(f.z)*front+abs(u.z)*height
  -- Worker speed is represented in GTA 1/50 m/s units, matching physics state.
  local v=s.moveSpeed or {}
  return {id,x,y,z,f.x,f.y,f.z,r.x,r.y,r.z,
    v.x or 0,v.y or 0,v.z or 0,width,front,front,height}
end
function M.native(samples)
  local out={}
  for i=1,#(samples or {}) do
    local s=samples[i]
    if s and s.id and s.shape and #s.shape>0 then
      -- The Atlas snapshot's pose and velocities are already physics-worker aligned.
      local pose={pos={x=s.x,y=s.y,z=s.z},
        right={x=s.rx,y=s.ry,z=s.rz},forward={x=s.fx,y=s.fy,z=s.fz},
        up={x=s.ux,y=s.uy,z=s.uz},moveSpeed={x=s.vx,y=s.vy,z=s.vz}}
      local row=makeRow(-100000-s.id,pose,s.shape,'box')
      if row then
        -- Keep the Atlas-derived center/size, but use the live native nose
        -- and consistent right axis for AI. The physical boxes are unchanged.
        local f=s.heading
        row[5],row[6],row[7]=f.x,f.y,f.z
        row[8],row[9],row[10]=f.y*s.uz-f.z*s.uy,f.z*s.ux-f.x*s.uz,f.x*s.uy-f.y*s.ux
        out[#out+1]=row
      end
    end
  end
  return out
end
local function manualSpheres(b)
  if b and b.entityId and not b.ownerEntityId and b.definition and
      b.definition.collision and b.state then
    local spheres=b.definition.collision.spheres
    if spheres and #spheres>0 then return spheres end
  end
end
function M.manual(bodies,count)
  local out={}
  for i=1,math.min(count or #(bodies or {}),#(bodies or {})) do
    local b=bodies[i]
    -- Exclude projectiles and detached debris: traffic participants are whole
    -- GELua cars/aircraft/boats, not every independently simulated fragment.
    local spheres=manualSpheres(b)
    if spheres then
      local row=makeRow(-200000-b.entityId,b.state,spheres,'sphere')
      if row then out[#out+1]=row end
    end
  end
  return out
end
-- Event-only GE revalidation of the same external heading source as the
-- worker. No driver-focus lookup or full proxy reconstruction is required.
function M.headOn(id,forward,native,manual,count)
  if not id or id>=-100000 then return false end
  for i=1,#(native or {}) do
    local s=native[i]
    if -100000-s.id==id then return oppositeFacing(forward,s.heading) end
  end
  for i=1,math.min(count or #(manual or {}),#(manual or {})) do
    local b=manual[i]
    if b and b.entityId and -200000-b.entityId==id and manualSpheres(b) then
      return oppositeFacing(forward,b.state.forward)
    end
  end
  return false
end
function M.build(native,manual,count)
  local out=M.native(native)
  local m=M.manual(manual,count)
  for i=1,#m do out[#out+1]=m[i] end
  return out
end
return M
