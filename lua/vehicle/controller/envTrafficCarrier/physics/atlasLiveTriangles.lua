-- EnvTraffic V317 experimental deforming JBeam triangle narrowphase.
-- Live topology is supplied cold by GE, live vertex positions for each Atlas
-- serial. Uses real, unshifted node positions and the same SA COL spheres as
-- the existing Atlas box solver. Does NOT change Atlas node force delivery.
local M={}
local sqrt,min,max=math.sqrt,math.min,math.max
local function finite(x)
  return type(x)=='number' and x==x and x<1e5 and x> -1e5
end
function M.clear(m)
  if not m then return false end
  m.liveTriangles=nil
  return true
end
function M.setTopology(m,gen,nodeCount,indices)
  if not m or m.gen~=gen or type(indices)~='table' then return false end
  nodeCount=tonumber(nodeCount)
  if not nodeCount or nodeCount<3 or nodeCount>5000 or nodeCount~=math.floor(nodeCount) or
     #indices==0 or #indices>90000 or #indices%3~=0 then return false end
  local faces={}
  for i=1,#indices,3 do
    local a,b,c=indices[i],indices[i+1],indices[i+2]
    if type(a)~='number' or type(b)~='number' or type(c)~='number' or
       a<1 or b<1 or c<1 or a>nodeCount or b>nodeCount or c>nodeCount or
       a==b or b==c or c==a or a~=math.floor(a) or b~=math.floor(b) or c~=math.floor(c) then
      return false
    end
    faces[#faces+1]={a,b,c,world={}}
  end
  m.liveTriangles={gen=gen,nodeCount=nodeCount,faces=faces,positions={},serial=-1,
    testedPairs=0,hitPairs=0}
  return true
end
function M.setFrame(m,gen,serial,points)
  local t=m and m.liveTriangles
  if not t or t.gen~=gen or not m or m.gen~=gen or serial~=m.serial or
      type(points)~='table' or #points~=t.nodeCount then return false end
  local dest=t.positions
  local ox,oy,oz=m.state.pos.x,m.state.pos.y,m.state.pos.z
  local maxRadius2=0
  for i=1,t.nodeCount do
    local p=points[i]
    if type(p)~='table' or #p~=3 or not finite(p[1]) or
       not finite(p[2]) or not finite(p[3]) then return false end
    local w=dest[i]
    if not w then w={};dest[i]=w end
    w[1],w[2],w[3]=ox+p[1],oy+p[2],oz+p[3]
    local r2=p[1]*p[1]+p[2]*p[2]+p[3]*p[3]
    if r2>maxRadius2 then maxRadius2=r2 end
  end
  -- Damaged protrusions must survive the old undeformed-box broadphase.
  t.extraRadius=max(0,sqrt(maxRadius2)-(m.radius or 0))
  -- Precompute bounds once per pose, never in the per-SA-sphere loop.
  for i=1,#t.faces do
    local f=t.faces[i]
    local a,b,c=dest[f[1]],dest[f[2]],dest[f[3]]
    local w=f.world
    w[1],w[2],w[3]=a[1],a[2],a[3]
    w[4],w[5],w[6]=b[1],b[2],b[3]
    w[7],w[8],w[9]=c[1],c[2],c[3]
    local cx,cy,cz=(a[1]+b[1]+c[1])/3,(a[2]+b[2]+c[2])/3,(a[3]+b[3]+c[3])/3
    local rad2=0
    for k=1,9,3 do
      local dx,dy,dz=w[k]-cx,w[k+1]-cy,w[k+2]-cz
      rad2=max(rad2,dx*dx+dy*dy+dz*dz)
    end
    w[10],w[11],w[12],w[13]=cx,cy,cz,sqrt(rad2)
  end
  t.serial=serial
  return true
end
function M.ready(m,serial)
  local t=m and m.liveTriangles
  return t~=nil and t.serial==serial and t.gen==m.gen and #t.faces>0
end
function M.contacts(traffic,m,out,col)
  local t=m.liveTriangles
  local balls=traffic.worldSpheres or {}
  local dirX,dirY,dirZ=m.state.pos.x-traffic.originX,m.state.pos.y-traffic.originY,m.state.pos.z-traffic.originZ
  local dirLen=sqrt(dirX*dirX+dirY*dirY+dirZ*dirZ)
  local count=0
  -- SA COL spheres against actual deforming native JBeam triangle surfaces.
  -- Radius check against a triangle bound prunes the expensive closest-point.
  for i=1,#balls do
    local s=balls[i]
    local radius=s[4]
    for j=1,#t.faces do
      local face=t.faces[j].world
      local dx,dy,dz=s[1]-face[10],s[2]-face[11],s[3]-face[12]
      local reach=radius+face[13]
      if dx*dx+dy*dy+dz*dz<reach*reach then
        local px,py,pz=col.closestTri(s[1],s[2],s[3],face)
        dx,dy,dz=px-s[1],py-s[2],pz-s[3]
        local dsq=dx*dx+dy*dy+dz*dz
        if dsq<radius*radius then
          local nx,ny,nz,depth
          if dsq>1e-10 then
            local d=sqrt(dsq)
            nx,ny,nz=dx/d,dy/d,dz/d;depth=radius-d
          elseif dirLen>1e-6 then
            nx,ny,nz=dirX/dirLen,dirY/dirLen,dirZ/dirLen;depth=radius
          else
            nx,ny,nz=0,1,0;depth=radius
          end
          -- Live deforming surface may protrude beyond its COM direction.
          -- A legacy centre-to-centre normal filter would reject genuine
          -- rear/side impacts on displaced corners; the closest-point
          -- normal here is defined by the actual two surfaces instead.
          count=col.addContact(out,count,nx,ny,nz,depth,px,py,pz,
            nx,ny,nz,1,true,traffic.rotorPose and i>=traffic.rotorFirst,false)
        end
      end
    end
  end
  if count>0 then
    -- Atlas still uses an original rigid-box patch for native node choice.
    -- V309 shifts worker boxes forward. In live-surface mode the contact
    -- remains at the ACTUAL native position, so undo that shift only for
    -- selecting the nearest Atlas patch; NEVER shift a live triangle contact.
    local bx=m.shape.worldBoxes
    local sx,sy,sz=m.leadX or 0,m.leadY or 0,m.leadZ or 0
    for k=1,count do
      local c=out[k]
      local best,bestDist=1,math.huge
      for j=1,#bx do
        local box=bx[j]
        local dx,dy,dz=c[5]-box.x+sx,c[6]-box.y+sy,c[7]-box.z+sz
        local lx=math.abs(dx*box.rx+dy*box.ry+dz*box.rz)-box.hx
        local ly=math.abs(dx*box.fx+dy*box.fy+dz*box.fz)-box.hy
        local lz=math.abs(dx*box.ux+dy*box.uy+dz*box.uz)-box.hz
        local d=max(0,lx)^2+max(0,ly)^2+max(0,lz)^2
        if d<bestDist then bestDist,best=d,j end
      end
      c[10]=best
      c[11],c[12],c[13]=c[5],c[6],c[7]
    end
    t.hitPairs=t.hitPairs+1
  end
  t.testedPairs=t.testedPairs+1
  return count
end
return M
