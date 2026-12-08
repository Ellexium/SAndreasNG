-- Atlas V047: projection of a localized impulse onto safe, distributed rigid modes.
-- Pure Lua and GE side only; sampled from the initial structural shell once
-- per vehicle generation and changed mass threshold. No native node calls.
local M={}
local sqrt,abs,mathmin,mathmax=math.sqrt,math.abs,math.min,math.max
local function cross(ax,ay,az,bx,by,bz)
  return ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx
end
local function inverseSym(a,b,c,d,e,f)
  -- [[a,b,c],[b,d,e],[c,e,f]]; reject near-singular distributions.
  local A=d*f-e*e;local B=c*e-b*f;local C=b*e-c*d
  local D=a*f-c*c;local E=b*c-a*e;local F=a*d-b*b
  local det=a*A+b*B+c*C
  if det<=1e-8 or det<1e-6*(a+d+f)^3 then return nil end
  return {A/det,B/det,C/det,D/det,E/det,F/det}
end
function M.build(points,bounds,minMass)
  if not points or not bounds then return nil,'no structural shell data' end
  local x0,x1=bounds.minx,bounds.maxx
  local y0,y1=bounds.miny,bounds.maxy
  local z0,z1=bounds.minz,bounds.maxz
  if not (x0 and x1 and y0 and y1 and z0 and z1) then return nil,'missing bounds' end
  local dx,dy,dz=x1-x0,y1-y0,z1-z0
  if dx<0.25 or dy<0.25 or dz<0.2 then return nil,'degenerate hull' end
  -- Choose load-bearing, outer-envelope nodes across the whole vehicle;
  -- never place compensation forces into an interior/occupant-only pool.
  -- 4 longitudinal x 3 lateral x 2 vertical bins, <=24 native nodes.
  local cells={}
  for i=1,#points do
    local p=points[i]
    local m=p.mass
    if m and m>=mathmax(1.75,minMass or 1.75) and p.cid~=nil then
      local nx=(p.x-x0)/dx;local ny=(p.y-y0)/dy;local nz=(p.z-z0)/dz
      local edge=mathmin(nx,1-nx,ny,1-ny)
      if edge<=0.20 then
        local ix=mathmin(3,mathmax(0,math.floor(nx*4)))
        local iy=mathmin(2,mathmax(0,math.floor(ny*3)))
        local iz=mathmin(1,mathmax(0,math.floor(nz*2)))
        local key=1+ix+4*iy+12*iz
        local old=cells[key]
        -- Favor outer and heavier nodes; never choose by part/model name.
        local score=m/(0.08+mathmax(edge,0))
        if not old or score>old.score then cells[key]={cid=p.cid,x=p.x,y=p.y,z=p.z,m=m,score=score} end
      end
    end
  end
  local nodes={}
  local mass,cx,cy,cz=0,0,0,0
  for _,p in pairs(cells) do
    nodes[#nodes+1]=p
    mass=mass+p.m;cx=cx+p.x*p.m;cy=cy+p.y*p.m;cz=cz+p.z*p.m
  end
  if mass<=0 or #nodes<8 then return nil,'insufficient exterior structural supports' end
  cx,cy,cz=cx/mass,cy/mass,cz/mass
  local a,b,c,d,e,f=0,0,0,0,0,0
  for i=1,#nodes do
    local p=nodes[i]
    p.rx,p.ry,p.rz=p.x-cx,p.y-cy,p.z-cz
    local x,y,z,m=p.rx,p.ry,p.rz,p.m
    a=a+m*(y*y+z*z);b=b-m*x*y;c=c-m*x*z
    d=d+m*(x*x+z*z);e=e-m*y*z;f=f+m*(x*x+y*y)
  end
  local inv=inverseSym(a,b,c,d,e,f)
  if not inv then return nil,'structural supports have singular inertia' end
  table.sort(nodes,function(x,y)return x.cid<y.cid end)
  return {nodes=nodes,mass=mass,cx=cx,cy=cy,cz=cz,inertiaInv=inv},nil
end
local function getPoint(box,cid)
  local nodes=box.contactCandidates
  if not nodes then return nil end
  for i=1,#nodes do if nodes[i].cid==cid then return nodes[i] end end
  return nil
end
function M.project(support,box,patch,jx,jy,jz,damage,push,rotation,quatRotate,quatInvRotate)
  if not support or not box or not box.q or not patch or #patch==0 then return nil,'no rigid support' end
  local q=box.q
  local lx,ly,lz=quatInvRotate(q,jx,jy,jz)
  -- Torque of the ORIGINAL selected actuator patch, not the visual hit point.
  local tx,ty,tz=0,0,0
  for i=1,#patch do
    local pt=patch[i]
    local p=getPoint(box,pt.cid)
    if not p then return nil,'contact node has no local position' end
    local rx,ry,rz=p.x-support.cx,p.y-support.cy,p.z-support.cz
    local ax,ay,az=cross(rx,ry,rz,lx*pt.weight,ly*pt.weight,lz*pt.weight)
    tx,ty,tz=tx+ax,ty+ay,tz+az
  end
  local inv=support.inertiaInv
  local alphax=inv[1]*tx+inv[2]*ty+inv[3]*tz
  local alphay=inv[2]*tx+inv[4]*ty+inv[5]*tz
  local alphaz=inv[3]*tx+inv[5]*ty+inv[6]*tz
  local linearDelta=push-damage
  local spinDelta=rotation-damage
  local extra={}
  local sumExtra=0
  for i=1,#support.nodes do
    local p=support.nodes[i]
    local share=p.m/support.mass
    local rx,ry,rz=cross(alphax,alphay,alphaz,p.rx,p.ry,p.rz)
    local ix=linearDelta*share*lx+spinDelta*p.m*rx
    local iy=linearDelta*share*ly+spinDelta*p.m*ry
    local iz=linearDelta*share*lz+spinDelta*p.m*rz
    local x,y,z=quatRotate(q,ix,iy,iz)
    extra[i]={cid=p.cid,x=x,y=y,z=z}
    sumExtra=sumExtra+sqrt(x*x+y*y+z*z)
  end
  -- Reject over-amplified corrections instead of damaging support beams.
  local raw=sqrt(jx*jx+jy*jy+jz*jz)
  if raw>1e-9 and sumExtra>3.0*raw then return nil,'correction exceeds structural support limit' end
  return extra,nil
end
return M
