-- V242: immutable, converted GTA COL physical primitives. Shadows are excluded.
-- Source is converter collision.json; GE transforms once into worker-local units.
-- Physics worker owns transformed spheres/triangles and narrowphase contacts.
local M={}
local sqrt,abs,max,min=math.sqrt,math.abs,math.max,math.min
local envelope=require("envTraffic/physics/predictiveEnvelope")
local rotorDisc=require("envTraffic/physics/rotorDisc")
function M.setRotorPose(shape,row)
  shape.rotorPose=row
  shape.rotorBalls=nil
end

local function finite(v)
  return type(v)=='number' and v==v and v>-1e5 and v<1e5
end

function M.validate(raw)
  if type(raw)~='table' or type(raw.spheres)~='table' or #raw.spheres==0
      or type(raw.faces)~='table' or #raw.faces>128 then return nil end
  local spheres={}
  for i=1,#raw.spheres do
    local row=raw.spheres[i]
    if type(row)~='table' or #row~=4 then return nil end
    for n=1,4 do if not finite(row[n]) then return nil end end
    if row[4]<=0.01 or row[4]>12 then return nil end
    spheres[i]={row[1],row[2],row[3],row[4]}
  end
  local pairSpheres={}
  local pairRaw=raw.pairSpheres or {}
  if type(pairRaw)~='table' or #pairRaw>128 then return nil end
  for i=1,#pairRaw do
    local row=pairRaw[i]
    if type(row)~='table' or #row~=4 then return nil end
    for n=1,4 do if not finite(row[n]) then return nil end end
    if row[4]<=0.01 or row[4]>12 then return nil end
    pairSpheres[i]={row[1],row[2],row[3],row[4]}
  end
  local atlasSpheres,atlasRadius
  if raw.atlasSpheres then
    local rows=raw.atlasSpheres
    if type(rows)~='table' or #rows==0 or #rows>512 then return nil end
    atlasSpheres,atlasRadius={},0
    for i=1,#rows do
      local row=rows[i]
      if type(row)~='table' or #row~=4 then return nil end
      for k=1,4 do if not finite(row[k]) then return nil end end
      if row[4]<=0.01 or row[4]>12 then return nil end
      atlasSpheres[i]={row[1],row[2],row[3],row[4]}
      atlasRadius=max(atlasRadius,sqrt(row[1]^2+row[2]^2+row[3]^2)+row[4])
    end
  end
  local faces={}
  for i=1,#raw.faces do
    local row=raw.faces[i]
    if type(row)~='table' or #row~=9 then return nil end
    for n=1,9 do if not finite(row[n]) then return nil end end
    local cx=(row[1]+row[4]+row[7])/3
    local cy=(row[2]+row[5]+row[8])/3
    local cz=(row[3]+row[6]+row[9])/3
    local radius=0
    for k=1,9,3 do
      local dx,dy,dz=row[k]-cx,row[k+1]-cy,row[k+2]-cz
      radius=max(radius,sqrt(dx*dx+dy*dy+dz*dz))
    end
    faces[i]={row[1],row[2],row[3],row[4],row[5],row[6],row[7],row[8],row[9],radius}
  end
  return {spheres=spheres,faces=faces,pairSpheres=pairSpheres,
    worldSpheres={},worldFaces={},sphereOwners=raw.sphereOwners,faceOwners=raw.faceOwners,rotorSpec=raw.rotorSpec,
    atlasSpheres=atlasSpheres,atlasRadius=atlasRadius,atlasBaseRadius=atlasRadius}
end

-- Called ONCE per active car per pair-solver tick, never once per candidate pair.
-- World arrays are updated in place to keep LuaJIT's allocator out of contacts.
function M.transform(shape,state,offsetX,offsetY,offsetZ)
  local p,r,f,u=state.pos,state.right,state.forward,state.up
  local px=p.x+(offsetX or 0);local py=p.y+(offsetY or 0);local pz=p.z+(offsetZ or 0)
  shape.originX,shape.originY,shape.originZ=px,py,pz
  local src,dst=shape.spheres,shape.worldSpheres
  for i=1,#src do
    local s=src[i];local w=dst[i]
    if not w then w={0,0,0,s[4]};dst[i]=w end
    local x,y,z=s[1],s[2],s[3]
    w[1]=px+r.x*x+f.x*y+u.x*z
    w[2]=py+r.y*x+f.y*y+u.y*z
    w[3]=pz+r.z*x+f.z*y+u.z*z
  end
  -- Pair-only wheels/landing supports are included in vehicle-vs-vehicle
  -- narrowphase, NOT in shape.spheres consumed by COL-to-ground solvers.
  local base=#src
  for i=1,#shape.pairSpheres do
    local s=shape.pairSpheres[i]
    local w=dst[base+i]
    if not w then w={0,0,0,0};dst[base+i]=w end
    local x,y,z=s[1],s[2],s[3]
    w[1]=px+r.x*x+f.x*y+u.x*z
    w[2]=py+r.y*x+f.y*y+u.y*z
    w[3]=pz+r.z*x+f.z*y+u.z*z
    w[4]=s[4]
  end
  base=base+#shape.pairSpheres
  shape.rotorFirst=base+1
  local rotor=shape.rotorPose
  if rotor then
    local balls=shape.rotorBalls
    if not balls then
      balls=rotorDisc.build(shape.rotorSpec,rotor[1],rotor[2],rotor[3],rotor[4])
      shape.rotorBalls=balls
    end
    for i=1,#balls do
      local s=balls[i];local w=dst[base+i]
      if not w then w={};dst[base+i]=w end
      local x,y,z=-s[1],-s[2],s[3]
      w[1]=px+r.x*x+f.x*y+u.x*z
      w[2]=py+r.y*x+f.y*y+u.y*z
      w[3]=pz+r.z*x+f.z*y+u.z*z
      w[4]=s[4]
    end
    base=base+#balls
  end
  for i=#dst,base+1,-1 do dst[i]=nil end
  src,dst=shape.faces,shape.worldFaces
  for i=1,#src do
    local face=src[i];local world=dst[i]
    if not world then world={};dst[i]=world end
    for k=1,9,3 do
      local x,y,z=face[k],face[k+1],face[k+2]
      world[k]=px+r.x*x+f.x*y+u.x*z
      world[k+1]=py+r.y*x+f.y*y+u.y*z
      world[k+2]=pz+r.z*x+f.z*y+u.z*z
    end
    world[10]=(world[1]+world[4]+world[7])/3
    world[11]=(world[2]+world[5]+world[8])/3
    world[12]=(world[3]+world[6]+world[9])/3
    world[13]=face[10]
    -- Plane test before the costlier closest-triangle operation. GTA's
    -- physical body sheets span large areas; their bounding spheres alone
    -- admit many impossible sphere/face pairs.
    local abx,aby,abz=world[4]-world[1],world[5]-world[2],world[6]-world[3]
    local acx,acy,acz=world[7]-world[1],world[8]-world[2],world[9]-world[3]
    local nx,ny,nz=aby*acz-abz*acy,abz*acx-abx*acz,abx*acy-aby*acx
    local norm=sqrt(nx*nx+ny*ny+nz*nz)
    if norm>1e-10 then world[14],world[15],world[16]=nx/norm,ny/norm,nz/norm
    else world[14],world[15],world[16]=0,0,0 end
  end
end

-- Ericson's closest-point test on a triangle, scalar form for no allocations.
local function closestTri(px,py,pz,t)
  local ax,ay,az,bx,by,bz,cx,cy,cz=t[1],t[2],t[3],t[4],t[5],t[6],t[7],t[8],t[9]
  local abx,aby,abz=bx-ax,by-ay,bz-az
  local acx,acy,acz=cx-ax,cy-ay,cz-az
  local apx,apy,apz=px-ax,py-ay,pz-az
  local d1=abx*apx+aby*apy+abz*apz
  local d2=acx*apx+acy*apy+acz*apz
  if d1<=0 and d2<=0 then return ax,ay,az end
  local bpx,bpy,bpz=px-bx,py-by,pz-bz
  local d3=abx*bpx+aby*bpy+abz*bpz
  local d4=acx*bpx+acy*bpy+acz*bpz
  if d3>=0 and d4<=d3 then return bx,by,bz end
  local vc=d1*d4-d3*d2
  if vc<=0 and d1>=0 and d3<=0 then
    local v=d1/(d1-d3)
    return ax+v*abx,ay+v*aby,az+v*abz
  end
  local cpx,cpy,cpz=px-cx,py-cy,pz-cz
  local d5=abx*cpx+aby*cpy+abz*cpz
  local d6=acx*cpx+acy*cpy+acz*cpz
  if d6>=0 and d5<=d6 then return cx,cy,cz end
  local vb=d5*d2-d1*d6
  if vb<=0 and d2>=0 and d6<=0 then
    local w=d2/(d2-d6)
    return ax+w*acx,ay+w*acy,az+w*acz
  end
  local va=d3*d6-d5*d4
  if va<=0 and d4-d3>=0 and d5-d6>=0 then
    local dx,dy,dz=cx-bx,cy-by,cz-bz
    local w=(d4-d3)/((d4-d3)+(d5-d6))
    return bx+w*dx,by+w*dy,bz+w*dz
  end
  local sum=va+vb+vc
  if abs(sum)<1e-12 then return ax,ay,az end
  local inv=1/sum
  local v=vb*inv;local w=vc*inv
  return ax+abx*v+acx*w,ay+aby*v+acy*w,az+abz*v+acz*w
end

-- A four-point candidate manifold reuses its storage between pair solves.
-- Keep spatially separate contacts instead of allowing one large sphere to
-- dictate the response of the entire chassis. No allocations on candidate hits.
local MANIFOLD_MAX=4
local function addContact(out,count,nx,ny,nz,penetration,cx,cy,cz,dirX,dirY,dirZ,dirLen,face,rotorA,rotorB,ownerA,ownerB)
  if penetration<=0 or penetration~=penetration then return count end
  local alignment=dirLen>0.01 and (nx*dirX+ny*dirY+nz*dirZ)/dirLen or 1
  -- Oppositely facing interior primitive overlaps are not exterior contacts.
  if alignment < -0.10 then return count end
  local score=min(penetration,1.2)*(0.20+0.80*max(0,alignment)^2)
  if face then score=score*1.08 end
  local slot=0
  for i=1,count do
    local c=out[i]
    local dx,dy,dz=c[5]-cx,c[6]-cy,c[7]-cz
    local normalDot=c[1]*nx+c[2]*ny+c[3]*nz
    if dx*dx+dy*dy+dz*dz<0.42*0.42 and normalDot>0.75 then
      if score<=c[8] then return count end
      slot=i;break
    end
  end
  if slot==0 then
    if count<MANIFOLD_MAX then
      count=count+1;slot=count
    else
      local weakest=1;local low=out[1][8]
      for i=2,count do if out[i][8]<low then weakest=i;low=out[i][8] end end
      if score<=low then return count end
      slot=weakest
    end
  end
  local c=out[slot]
  if not c then c={};out[slot]=c end
  c[1],c[2],c[3],c[4]=nx,ny,nz,penetration
  c[5],c[6],c[7],c[8],c[9]=cx,cy,cz,score,face and 1 or 0
  c[17],c[18]=rotorA,rotorB
  c[19],c[20]=ownerA,ownerB
  c[11],c[12],c[13]=nil,nil,nil
  return count
end

-- Evaluate the compact GTA spheres AND Rockstar's authored physical faces;
-- the 194-triangle GTA shadow model is never used for physics. Returns the
-- number of independently selected contacts stored in the reusable array.
local function sphereOwner(shape,i)
  if shape.rotorPose and i>=shape.rotorFirst then return -1 end
  return shape.sphereOwners[i] or 0
end
function M.contacts(a,b,out)
  local sa,sb=a.worldSpheres,b.worldSpheres
  local fa,fb=a.worldFaces,b.worldFaces
  local dirX,dirY,dirZ=b.originX-a.originX,b.originY-a.originY,b.originZ-a.originZ
  local dirLen=sqrt(dirX*dirX+dirY*dirY+dirZ*dirZ)
  local count=0
  for i=1,#sa do
    local s=sa[i]
    for j=1,#sb do
      local o=sb[j]
      local dx,dy,dz=o[1]-s[1],o[2]-s[2],o[3]-s[3]
      local radius=s[4]+o[4]
      local dsq=dx*dx+dy*dy+dz*dz
      if dsq<radius*radius and dsq>1e-10 then
        local d=sqrt(dsq)
        local nx,ny,nz=dx/d,dy/d,dz/d
        count=addContact(out,count,nx,ny,nz,radius-d,
          (s[1]+nx*s[4]+o[1]-nx*o[4])*0.5,
          (s[2]+ny*s[4]+o[2]-ny*o[4])*0.5,
          (s[3]+nz*s[4]+o[3]-nz*o[4])*0.5,
          dirX,dirY,dirZ,dirLen,false,a.rotorPose and i>=a.rotorFirst,b.rotorPose and j>=b.rotorFirst,
          a.sphereOwners and sphereOwner(a,i),b.sphereOwners and sphereOwner(b,j))
      end
    end
  end
  -- Sphere A against physical triangles B.
  for i=1,#sa do
    local s=sa[i]
    for j=1,#fb do
      local face=fb[j]
      local dx,dy,dz=s[1]-face[10],s[2]-face[11],s[3]-face[12]
      local radius=s[4]+face[13]
      local planeDist=(s[1]-face[1])*face[14]+(s[2]-face[2])*face[15]+(s[3]-face[3])*face[16]
      if dx*dx+dy*dy+dz*dz<radius*radius and planeDist*planeDist<s[4]*s[4] then
        local px,py,pz=closestTri(s[1],s[2],s[3],face)
        dx,dy,dz=px-s[1],py-s[2],pz-s[3]
        local dsq=dx*dx+dy*dy+dz*dz
        if dsq<s[4]*s[4] and dsq>1e-10 then
          local d=sqrt(dsq)
          local nx,ny,nz=dx/d,dy/d,dz/d
          count=addContact(out,count,nx,ny,nz,s[4]-d,
            (px+s[1]+nx*s[4])*0.5,
            (py+s[2]+ny*s[4])*0.5,
            (pz+s[3]+nz*s[4])*0.5,
            dirX,dirY,dirZ,dirLen,true,a.rotorPose and i>=a.rotorFirst,false,
            a.sphereOwners and sphereOwner(a,i),b.faceOwners and b.faceOwners[j])
        end
      end
    end
  end
  -- Sphere B against physical triangles A. Normal remains A -> B.
  for i=1,#sb do
    local s=sb[i]
    for j=1,#fa do
      local face=fa[j]
      local dx,dy,dz=s[1]-face[10],s[2]-face[11],s[3]-face[12]
      local radius=s[4]+face[13]
      local planeDist=(s[1]-face[1])*face[14]+(s[2]-face[2])*face[15]+(s[3]-face[3])*face[16]
      if dx*dx+dy*dy+dz*dz<radius*radius and planeDist*planeDist<s[4]*s[4] then
        local px,py,pz=closestTri(s[1],s[2],s[3],face)
        dx,dy,dz=s[1]-px,s[2]-py,s[3]-pz
        local dsq=dx*dx+dy*dy+dz*dz
        if dsq<s[4]*s[4] and dsq>1e-10 then
          local d=sqrt(dsq)
          local nx,ny,nz=dx/d,dy/d,dz/d
          count=addContact(out,count,nx,ny,nz,s[4]-d,
            (px+s[1]-nx*s[4])*0.5,
            (py+s[2]-ny*s[4])*0.5,
            (pz+s[3]-nz*s[4])*0.5,
            dirX,dirY,dirZ,dirLen,true,false,b.rotorPose and i>=b.rotorFirst,
            a.faceOwners and a.faceOwners[j],b.sphereOwners and sphereOwner(b,i))
        end
      end
    end
  end
  return count
end

-- Earliest simultaneous-time crossing of a moving point and a stationary sphere.
-- Both bodies are evaluated at the same fraction of the same prediction horizon.
local function crossingTime(x,y,z,dx,dy,dz,radius,startT)
  local sx,sy,sz=x+dx*startT,y+dy*startT,z+dz*startT
  local rr=radius*radius
  if sx*sx+sy*sy+sz*sz<=rr then return startT end
  local aa=dx*dx+dy*dy+dz*dz
  if aa<1e-12 then return nil end
  local bb=x*dx+y*dy+z*dz
  local disc=bb*bb-aa*(x*x+y*y+z*z-rr)
  if disc<0 then return nil end
  local t=(-bb-sqrt(disc))/aa
  if t>=startT and t<=1 then return t end
end

local function triangleDistance2(s,face,vx,vy,vz,t)
  local x,y,z=s[1]+vx*t,s[2]+vy*t,s[3]+vz*t
  local px,py,pz=closestTri(x,y,z,face)
  local dx,dy,dz=x-px,y-py,z-pz
  return dx*dx+dy*dy+dz*dz,px,py,pz,dx,dy,dz
end

-- Edge contacts use the point-to-segment distance quadratic. The closest
-- point changes only when its projection passes either endpoint, giving at
-- most three intervals and no iterative triangle-distance search.
local function edgeTime(s,face,ia,ib,vx,vy,vz,startT,limitT,bestT)
  local ex,ey,ez=face[ib]-face[ia],face[ib+1]-face[ia+1],face[ib+2]-face[ia+2]
  local e2=ex*ex+ey*ey+ez*ez
  if e2<1e-12 then return bestT end
  local wx,wy,wz=s[1]-face[ia],s[2]-face[ia+1],s[3]-face[ia+2]
  local u0=(wx*ex+wy*ey+wz*ez)/e2
  local uv=(vx*ex+vy*ey+vz*ez)/e2
  local cut1,cut2=-math.huge,-math.huge
  if abs(uv)>1e-12 then
    local a=-u0/uv;local b=(1-u0)/uv
    cut1,cut2=min(a,b),max(a,b)
  end
  local lo=startT
  for i=1,3 do
    local hi=min(limitT,i==1 and cut1 or (i==2 and cut2 or limitT))
    if hi>lo then
      local u=u0+uv*(lo+hi)*0.5
      local px,py,pz,dx,dy,dz
      if u<=0 then px,py,pz=wx,wy,wz;dx,dy,dz=vx,vy,vz
      elseif u>=1 then
        px,py,pz=wx-ex,wy-ey,wz-ez;dx,dy,dz=vx,vy,vz
      else
        px,py,pz=wx-u0*ex,wy-u0*ey,wz-u0*ez
        dx,dy,dz=vx-uv*ex,vy-uv*ey,vz-uv*ez
      end
      local t=crossingTime(px,py,pz,dx,dy,dz,s[4],lo)
      if t and t<=hi and t<bestT then bestT=t end
    end
    lo=max(lo,hi)
  end
  return bestT
end

-- Two-sided sphere/face TOI. An intersection must approach the face plane
-- or one of its three edges. The analytic edge tests include the vertices.
local function triangleTime(s,face,vx,vy,vz,startT,limitT)
  local r=s[4]
  if not crossingTime(s[1]-face[10],s[2]-face[11],s[3]-face[12],
      vx,vy,vz,r+face[13],startT) then return nil end
  local nx,ny,nz=face[14],face[15],face[16]
  local d0=(s[1]-face[1])*nx+(s[2]-face[2])*ny+(s[3]-face[3])*nz
  local dv=vx*nx+vy*ny+vz*nz
  local dStart,dEnd=d0+dv*startT,d0+dv*limitT
  if (dStart>r and dEnd>r) or (dStart< -r and dEnd< -r) then return nil end
  if triangleDistance2(s,face,vx,vy,vz,startT)<=r*r then return startT end
  local bestT=limitT+1e-8
  if abs(dv)>1e-10 then
    for sign=-1,1,2 do
      local t=(sign*r-d0)/dv
      if t>=startT and t<=limitT and t<bestT then
        local x=s[1]+vx*t-nx*sign*r
        local y=s[2]+vy*t-ny*sign*r
        local z=s[3]+vz*t-nz*sign*r
        local qx,qy,qz=closestTri(x,y,z,face)
        local dx,dy,dz=x-qx,y-qy,z-qz
        if dx*dx+dy*dy+dz*dz<1e-9 then bestT=t end
      end
    end
  end
  bestT=edgeTime(s,face,1,4,vx,vy,vz,startT,limitT,bestT)
  bestT=edgeTime(s,face,4,7,vx,vy,vz,startT,limitT,bestT)
  bestT=edgeTime(s,face,7,1,vx,vy,vz,startT,limitT,bestT)
  if bestT<=limitT then return bestT end
end

-- One speculative time-of-impact contact per pair, never an artificial
-- penetration manifold. Actual physical COL always takes precedence.
-- Slots 11-16 are contact positions on each ORIGINAL physical body, so
-- impulses act at real moment arms even when their predictive shapes meet
-- far ahead of their current poses.
function M.sweptPair(a,b,out,squish)
  local ax,ay,az=a._pairDx,a._pairDy,a._pairDz
  local bx,by,bz=b._pairDx,b._pairDy,b._pairDz
  local rx,ry,rz=bx-ax,by-ay,bz-az
  local _,startT,endT=envelope.physicalAndPredictedInterval(rx,ry,rz,squish)
  if endT==0 then return 0 end
  local ca,cb=a.car.collision,b.car.collision
  local sa,sb=ca.worldSpheres,cb.worldSpheres
  local bestT=1.000001
  local nx,ny,nz,paX,paY,paZ,pbX,pbY,pbZ,faceHit,rotorA,rotorB,ownerA,ownerB
  for i=1,#sa do
    local s=sa[i]
    for j=1,#sb do
      local o=sb[j]
      local dx,dy,dz=o[1]-s[1],o[2]-s[2],o[3]-s[3]
      local t=crossingTime(dx,dy,dz,rx,ry,rz,s[4]+o[4],startT)
      if t and t<bestT then
        local xx,yy,zz=dx+rx*t,dy+ry*t,dz+rz*t
        local d=sqrt(xx*xx+yy*yy+zz*zz)
        if d>1e-8 then
          local ux,uy,uz=xx/d,yy/d,zz/d
          if ux*rx+uy*ry+uz*rz < -1e-8 then
            bestT=t;nx,ny,nz=ux,uy,uz
            paX,paY,paZ=s[1]+ux*s[4],s[2]+uy*s[4],s[3]+uz*s[4]
            pbX,pbY,pbZ=o[1]-ux*o[4],o[2]-uy*o[4],o[3]-uz*o[4]
            faceHit=false
            rotorA,rotorB=ca.rotorPose and i>=ca.rotorFirst,cb.rotorPose and j>=cb.rotorFirst
            ownerA,ownerB=ca.sphereOwners and sphereOwner(ca,i),cb.sphereOwners and sphereOwner(cb,j)
          end
        end
      end
    end
  end
  -- Sphere A against moving B faces, in B's relative stationary frame.
  for i=1,#sa do
    local s=sa[i]
    for j=1,#cb.worldFaces do
      local f=cb.worldFaces[j]
      local t=triangleTime(s,f,-rx,-ry,-rz,startT,min(1,bestT))
      if t and t<bestT then
        local _,qx,qy,qz,dx,dy,dz=triangleDistance2(s,f,-rx,-ry,-rz,t)
        local len=sqrt(dx*dx+dy*dy+dz*dz)
        if len>1e-8 then
          local ux,uy,uz=-dx/len,-dy/len,-dz/len
          if ux*rx+uy*ry+uz*rz < -1e-8 then
            bestT=t;nx,ny,nz=ux,uy,uz
            paX,paY,paZ=s[1]+ux*s[4],s[2]+uy*s[4],s[3]+uz*s[4]
            pbX,pbY,pbZ=qx,qy,qz;faceHit=true
            rotorA,rotorB=ca.rotorPose and i>=ca.rotorFirst,false
            ownerA,ownerB=ca.sphereOwners and sphereOwner(ca,i),cb.faceOwners and cb.faceOwners[j]
          end
        end
      end
    end
  end
  -- Sphere B against moving A faces. The normal still points A -> B.
  for i=1,#sb do
    local s=sb[i]
    for j=1,#ca.worldFaces do
      local f=ca.worldFaces[j]
      local t=triangleTime(s,f,rx,ry,rz,startT,min(1,bestT))
      if t and t<bestT then
        local _,qx,qy,qz,dx,dy,dz=triangleDistance2(s,f,rx,ry,rz,t)
        local len=sqrt(dx*dx+dy*dy+dz*dz)
        if len>1e-8 then
          local ux,uy,uz=dx/len,dy/len,dz/len
          if ux*rx+uy*ry+uz*rz < -1e-8 then
            bestT=t;nx,ny,nz=ux,uy,uz
            paX,paY,paZ=qx,qy,qz
            pbX,pbY,pbZ=s[1]-ux*s[4],s[2]-uy*s[4],s[3]-uz*s[4]
            faceHit=true
            rotorA,rotorB=false,cb.rotorPose and i>=cb.rotorFirst
            ownerA,ownerB=ca.faceOwners and ca.faceOwners[j],cb.sphereOwners and sphereOwner(cb,i)
          end
        end
      end
    end
  end
  if bestT>1 then return 0 end
  local c=out[1]
  if not c then c={};out[1]=c end
  c[1],c[2],c[3],c[4]=nx,ny,nz,0
  c[5],c[6],c[7]=(paX+pbX)*0.5,(paY+pbY)*0.5,(paZ+pbZ)*0.5
  c[8],c[9],c[10]=0,faceHit and 1 or 0,bestT
  c[11],c[12],c[13]=paX,paY,paZ
  c[14],c[15],c[16]=pbX,pbY,pbZ
  c[17],c[18]=rotorA,rotorB
  c[19],c[20]=ownerA,ownerB
  return 1
end

-- Only wheel-supported, nearly parallel cars on the same road surface
-- receive planar side-contact normals. This eliminates artificial climbing
-- from mismatched auxiliary COL sphere radii, without flattening genuine
-- airborne, rolled-over, stacked, or vertical-impact contacts.
function M.groundedLateralNormal(a,b,nx,ny,nz)
  -- Flying vehicles retain vertical contact normals even when touching ground.
  -- In particular, a landing helicopter must not tunnel through a manually
  -- driven VLua car simply because both had wheel support in this frame.
  if a._full3D or b._full3D then return nx,ny,nz,false end
  if (a._colWheelSupport or 0)<2 or (b._colWheelSupport or 0)<2 then return nx,ny,nz,false end
  local sa,sb=a.state,b.state
  if sa.up.z<0.78 or sb.up.z<0.78 then return nx,ny,nz,false end
  if sa.up.x*sb.up.x+sa.up.y*sb.up.y+sa.up.z*sb.up.z<0.94 then return nx,ny,nz,false end
  local ga,gb=a.groundPoint,b.groundPoint
  local na,nb=a.groundNormal,b.groundNormal
  if not (ga and gb and na and nb) then return nx,ny,nz,false end
  if sa.up.x*na.x+sa.up.y*na.y+sa.up.z*na.z<0.90 or
     sb.up.x*nb.x+sb.up.y*nb.y+sb.up.z*nb.z<0.90 then return nx,ny,nz,false end
  local gx,gy,gz=na.x+nb.x,na.y+nb.y,na.z+nb.z
  local gl=sqrt(gx*gx+gy*gy+gz*gz)
  if gl<0.8 then return nx,ny,nz,false end
  gx,gy,gz=gx/gl,gy/gl,gz/gl
  local floorDelta=(ga.x-gb.x)*gx+(ga.y-gb.y)*gy+(ga.z-gb.z)*gz
  if abs(floorDelta)>0.40 then return nx,ny,nz,false end
  local vertical=nx*gx+ny*gy+nz*gz
  local px,py,pz=nx-vertical*gx,ny-vertical*gy,nz-vertical*gz
  local h=sqrt(px*px+py*py+pz*pz)
  if h<0.25 then return nil end -- no lateral normal on an interior vertical overlap
  return px/h,py/h,pz/h,true
end


-- V257: same-ground lateral contact rule for COL -> native Atlas boxes.
-- Traffic/COL pairs already use groundedLateralNormal above, but the native
-- JBeam path bypassed it. Determine admissibility ONCE per collision pair;
-- do not force planar normals on roof drops, stacked vehicles or airborne hits.
-- Returns shared ground-plane normal only when both vehicle proxies appear
-- upright, supported and near the same road plane. No allocations.
function M.atlasGroundedBasis(traffic,player)
  if traffic._full3D then return nil end
  if (traffic._colWheelSupport or 0)<2 then return nil end
  local ts,ps=traffic.state,player.state
  local g=traffic.groundNormal
  local gp=traffic.groundPoint
  if not (ts and ps and g and gp and player.shape and player.shape.worldBoxes) or ps.propLimit then return nil end
  if ts.up.z<0.78 or ps.up.z<0.78 then return nil end
  local gx,gy,gz=g.x,g.y,g.z
  local gl=sqrt(gx*gx+gy*gy+gz*gz)
  if gl<0.8 then return nil end
  gx,gy,gz=gx/gl,gy/gl,gz/gl
  if ts.up.x*gx+ts.up.y*gy+ts.up.z*gz<0.90 or
     ps.up.x*gx+ps.up.y*gy+ps.up.z*gz<0.90 then return nil end
  if ts.up.x*ps.up.x+ts.up.y*ps.up.y+ts.up.z*ps.up.z<0.94 then return nil end
  -- A JBeam vehicle travelling vertically should retain the 3D collision
  -- normal, even if it briefly passes near road level on a jump or drop.
  if abs((ps.moveSpeed.z or 0)*50)>1.5 then return nil end
  local boxes=player.shape.worldBoxes
  if #boxes==0 then return nil end
  -- Lowest point of the Atlas structural proxy above the traffic wheel
  -- contact's ground plane. Using the road normal rather than world Z also
  -- handles modest road slopes. The proxy is a body shell, not a tire model,
  -- so ground clearance is deliberately allowed up to 1.45 metres.
  local minPlane=1e9
  for i=1,#boxes do
    local b=boxes[i]
    -- Ground classification uses the actual JBeam position, not the
    -- forward-shifted worker collision box (which may move vertically).
    local d=(b.x-(player.leadX or 0)-gp.x)*gx+
      (b.y-(player.leadY or 0)-gp.y)*gy+
      (b.z-(player.leadZ or 0)-gp.z)*gz
    local hx=abs(b.rx*gx+b.ry*gy+b.rz*gz)*b.hx
    local hy=abs(b.fx*gx+b.fy*gy+b.fz*gz)*b.hy
    local hz=abs(b.ux*gx+b.uy*gy+b.uz*gz)*b.hz
    local foot=d-hx-hy-hz
    if foot<minPlane then minPlane=foot end
  end
  if minPlane< -0.45 or minPlane>1.45 then return nil end
  return gx,gy,gz
end

-- On same-ground lateral contacts, retain the original world contact point
-- and depth but solve the normal in the shared road tangent plane. A nearly
-- pure vertical sphere/box overlap has no stable lateral axis and is dropped,
-- rather than arbitrarily choosing an upward/downward normal.
function M.projectAtlasLateralNormal(nx,ny,nz,gx,gy,gz)
  local vertical=nx*gx+ny*gy+nz*gz
  local px,py,pz=nx-vertical*gx,ny-vertical*gy,nz-vertical*gz
  local h=sqrt(px*px+py*py+pz*pz)
  if h<0.25 then return nil,nil,nil,false end
  if abs(vertical)<1e-5 then return nx,ny,nz,false end
  return px/h,py/h,pz/h,true
end


-- SA collision spheres vs Atlas's JBeam-derived oriented boxes. This is deliberately
-- asymmetric: A is an SA rigid body, B is the native player's Atlas
-- compound. Normals point from traffic to player. Results use the existing
-- four-contact storage and carry Atlas box index in slot 10.
local function segmentBoxGradient(lx,ly,lz,ex,ey,ez,hx,hy,hz,t)
  local x,y,z=lx+ex*t,ly+ey*t,lz+ez*t
  return (x-max(-hx,min(hx,x)))*ex+
    (y-max(-hy,min(hy,y)))*ey+
    (z-max(-hz,min(hz,z)))*ez
end

-- SA contact spheres become velocity-swept capsules ONLY in JBeam
-- collision queries. The GTA physical transform and terrain/traffic contacts
-- retain their original sphere/triangle geometry. This is an exact closest
-- segment-to-OBB distance (monotone derivative root), not endpoint sampling.
function M.atlasBoxContacts(a,player,out,sweepX,sweepY,sweepZ,squish,balls)
  balls=balls or a.worldSpheres
  local boxes=player.worldBoxes
  local dx,dy,dz=player.originX-a.originX,player.originY-a.originY,player.originZ-a.originZ
  local dl=sqrt(dx*dx+dy*dy+dz*dz)
  local count=0
  local sweep,trim,remain=envelope.capsuleInterval(sweepX or 0,sweepY or 0,sweepZ or 0,squish or 0)
  for i=1,#balls do
    local s=balls[i]
    for j=1,#boxes do
      local b=boxes[j]
      local vx,vy,vz=s[1]-b.x,s[2]-b.y,s[3]-b.z
      local lx=vx*b.rx+vy*b.ry+vz*b.rz
      local ly=vx*b.fx+vy*b.fy+vz*b.fz
      local lz=vx*b.ux+vy*b.uy+vz*b.uz
      local ex,ey,ez=0,0,0
      local t=0
      if sweep then
        ex=(sweepX*b.rx+sweepY*b.ry+sweepZ*b.rz)
        ey=(sweepX*b.fx+sweepY*b.fy+sweepZ*b.fz)
        ez=(sweepX*b.ux+sweepY*b.uy+sweepZ*b.uz)
        lx=lx+ex*trim;ly=ly+ey*trim;lz=lz+ez*trim
        ex=ex*remain;ey=ey*remain;ez=ez*remain
        -- A swept sphere's axis spans must reach the box before minimizing.
        -- When disjoint, no precise segment/box work is necessary.
        if min(lx,lx+ex)>b.hx+s[4] or max(lx,lx+ex)<-b.hx-s[4] or
           min(ly,ly+ey)>b.hy+s[4] or max(ly,ly+ey)<-b.hy-s[4] or
           min(lz,lz+ez)>b.hz+s[4] or max(lz,lz+ez)<-b.hz-s[4] then
          t=-1
        else
        -- The derivative of segment-to-box distance is monotone; solve
        -- one scalar root without allocating a new closure for every pair.
        if segmentBoxGradient(lx,ly,lz,ex,ey,ez,b.hx,b.hy,b.hz,0)<0 then
          if segmentBoxGradient(lx,ly,lz,ex,ey,ez,b.hx,b.hy,b.hz,1)<=0 then t=1
          else
            local low,high=0,1
            for iteration=1,15 do
              local mid=(low+high)*.5
              if segmentBoxGradient(lx,ly,lz,ex,ey,ez,b.hx,b.hy,b.hz,mid)<0 then low=mid else high=mid end
            end
            t=(low+high)*.5
          end
        end
        end
      end
      if t>=0 and (sweep or (abs(lx)<b.hx+s[4] and abs(ly)<b.hy+s[4] and abs(lz)<b.hz+s[4])) then
      local sx,sy,sz=lx+ex*t,ly+ey*t,lz+ez*t
      local qx=max(-b.hx,min(b.hx,sx))
      local qy=max(-b.hy,min(b.hy,sy))
      local qz=max(-b.hz,min(b.hz,sz))
      local px=b.x+qx*b.rx+qy*b.fx+qz*b.ux
      local py=b.y+qx*b.ry+qy*b.fy+qz*b.uy
      local pz=b.z+qx*b.rz+qy*b.fz+qz*b.uz
      local absoluteFraction=trim+remain*t
      local cx=s[1]+(sweepX or 0)*absoluteFraction
      local cy=s[2]+(sweepY or 0)*absoluteFraction
      local cz=s[3]+(sweepZ or 0)*absoluteFraction
      local nx,ny,nz=px-cx,py-cy,pz-cz
      local sq=nx*nx+ny*ny+nz*nz
      if sq<s[4]*s[4] then
        local depth
        if sq>1e-10 then
          local d=sqrt(sq);nx,ny,nz=nx/d,ny/d,nz/d
          depth=s[4]-d
        else
          if dl>1e-6 then nx,ny,nz=dx/dl,dy/dl,dz/dl
          else nx,ny,nz=0,1,0 end
          depth=s[4]
        end
        count=addContact(out,count,nx,ny,nz,depth,px,py,pz,nx,ny,nz,1,true,a.rotorPose and i>=a.rotorFirst,false)
        for k=1,count do
          local c=out[k]
          if c[5]==px and c[6]==py and c[7]==pz then
            c[10]=j
            c[11]=absoluteFraction -- fraction along the full original sweep for native lever mapping
            break
          end
        end
      end
      end
    end
  end
  return count
end

-- Compatibility for one-contact callers and geometry regression tests.
local singleContactScratch={}
function M.pair(a,b)
  local count=M.contacts(a,b,singleContactScratch)
  if count==0 then return nil,2 end
  local best=singleContactScratch[1]
  for i=2,count do
    if singleContactScratch[i][8]>best[8] then best=singleContactScratch[i] end
  end
  return best[1],best[2],best[3],best[4],best[5],best[6],best[7]
end
-- V261: an optional GTA-SA-style *collision-only* hull surrounding the native
-- player. This is a COL sheet/sphere composite, NOT a second physics body.
-- Build once when Atlas boxes are admitted; only world transforms occur per pose.
-- V262: dense perimeter spheres plus the continuous six-sided GTA COL skin.
-- Horizontal padding is independent of signed total-height adjustment and
-- local vertical offset. Atlas receivers, the native JBeam, and all its
-- physical geometry remain untouched. Rebuilt only on settings changes.
function M.buildAtlasGhostShell(boxes,margin,heightChange,verticalOffset)
  if not boxes or #boxes==0 then return nil end
  margin=tonumber(margin) or 0
  if margin~=margin or margin<0 or margin==math.huge or margin==-math.huge then margin=0 end
  heightChange=tonumber(heightChange) or 0
  if heightChange~=heightChange or heightChange==math.huge or heightChange==-math.huge then heightChange=0 end
  verticalOffset=tonumber(verticalOffset) or 0
  if verticalOffset~=verticalOffset or verticalOffset==math.huge or verticalOffset==-math.huge then verticalOffset=0 end
  local xmin,xmax,ymin,ymax,zmin,zmax
  for i=1,#boxes do
    local b=boxes[i]
    local x0,x1=b.cx-b.hx,b.cx+b.hx
    local y0,y1=b.cy-b.hy,b.cy+b.hy
    local z0,z1=b.cz-b.hz,b.cz+b.hz
    xmin=xmin and min(xmin,x0) or x0;xmax=xmax and max(xmax,x1) or x1
    ymin=ymin and min(ymin,y0) or y0;ymax=ymax and max(ymax,y1) or y1
    zmin=zmin and min(zmin,z0) or z0;zmax=zmax and max(zmax,z1) or z1
  end
  if xmax-xmin<.1 or ymax-ymin<.1 or zmax-zmin<.1 then return nil end
  xmin=xmin-margin;xmax=xmax+margin
  ymin=ymin-margin;ymax=ymax+margin
  -- Signed adjustment changes TOTAL shell height, centred on the native
  -- bounds. A separate local-up offset raises/lowers the whole shell.
  -- Prevent inverted or degenerate geometry even for large negative values.
  local centre=(zmin+zmax)*0.5+verticalOffset
  local halfHeight=max(.05,((zmax-zmin)+heightChange)*0.5)
  zmin,zmax=centre-halfHeight,centre+halfHeight
  local width=xmax-xmin;local length=ymax-ymin;local height=zmax-zmin
  local radius=min(width*.5,height*.5,max(.12,min(.36,width*.19,height*.31)))
  -- Centres sit INSIDE the padded outside faces, such that their surfaces
  -- meet the faces. No separated arc of spheres is allowed to dictate the
  -- vehicle's silhouette while the continuous collision triangles remain.
  local x0,x1=xmin+radius,xmax-radius
  local y0,y1=ymin+radius,ymax-radius
  local z0,z1=zmin+radius,zmax-radius
  if x0>x1 then x0,x1=(xmin+xmax)*.5,(xmin+xmax)*.5 end
  if y0>y1 then y0,y1=(ymin+ymax)*.5,(ymin+ymax)*.5 end
  if z0>z1 then z0,z1=(zmin+zmax)*.5,(zmin+zmax)*.5 end
  local zRows=height>1.15 and 3 or 2
  -- Typical generated shells have up to 78 spheres. Taller/longer bodies gain more
  -- lateral sample points without quadratic voxel grids in the narrowphase.
  local along=max(3,min(10,math.ceil(length/.78)+1))
  local across=max(3,min(5,math.ceil(width/.78)+1))
  local raw={spheres={},faces={}}
  local function append(x,y,z) raw.spheres[#raw.spheres+1]={x,y,z,radius} end
  for iz=1,zRows do
    local z=z0+(z1-z0)*(iz-1)/(zRows-1)
    for iy=1,along do
      local y=y0+(y1-y0)*(iy-1)/(along-1)
      append(x0,y,z);append(x1,y,z)
    end
    -- Front and rear face spheres. Skip both corners already authored by
    -- the lateral strings, preserving manifold diversity and hot-path cost.
    for ix=2,across-1 do
      local x=x0+(x1-x0)*(ix-1)/(across-1)
      append(x,y0,z);append(x,y1,z)
    end
  end
  local v={
    {xmin,ymin,zmin},{xmax,ymin,zmin},{xmax,ymax,zmin},{xmin,ymax,zmin},
    {xmin,ymin,zmax},{xmax,ymin,zmax},{xmax,ymax,zmax},{xmin,ymax,zmax}}
  local quads={{1,2,3,4},{5,8,7,6},{1,5,6,2},{2,6,7,3},{3,7,8,4},{4,8,5,1}}
  for i=1,#quads do
    local q=quads[i]
    local function add(a,b,c)
      local x,y,z=v[a],v[b],v[c]
      raw.faces[#raw.faces+1]={x[1],x[2],x[3],y[1],y[2],y[3],z[1],z[2],z[3]}
    end
    add(q[1],q[2],q[3]);add(q[1],q[3],q[4])
  end
  local shape=M.validate(raw)
  if shape then
    shape.bounds={xmin,xmax,ymin,ymax,zmin,zmax}
    shape.margin=margin;shape.heightChange=heightChange;shape.verticalOffset=verticalOffset
  end
  return shape
end

-- V301: one mutable speculative shell. Extend its ORIGINAL V299 geometry
-- along any signed vehicle-local axis; never grow the real green collider.
-- Cached source coordinates are preserved to prevent cumulative drift.
-- The old lengthwise helper delegates here for V264 callers/tests.
function M.setGhostDirectionalExtension(shape,xPlus,xMinus,yPlus,yMinus,zPlus,zMinus)
  if not shape or not shape.bounds then return end
  local function reach(n)
    n=tonumber(n) or 0
    return n==n and n>=0 and n<math.huge and n or 0
  end
  xPlus,xMinus=reach(xPlus),reach(xMinus)
  yPlus,yMinus=reach(yPlus),reach(yMinus)
  zPlus,zMinus=reach(zPlus),reach(zMinus)
  local bb=shape.bounds
  local x0,x1,y0,y1,z0,z1=bb[1],bb[2],bb[3],bb[4],bb[5],bb[6]
  local sx=(x1-x0+xPlus+xMinus)/(x1-x0)
  local sy=(y1-y0+yPlus+yMinus)/(y1-y0)
  local sz=(z1-z0+zPlus+zMinus)/(z1-z0)
  if sx==math.huge or sy==math.huge or sz==math.huge then return end
  for i=1,#shape.spheres do
    local s=shape.spheres[i]
    if not s[5] then s[5],s[6],s[7]=s[2],s[1],s[3] end
    s[1]=x0-xMinus+(s[6]-x0)*sx
    s[2]=y0-yMinus+(s[5]-y0)*sy
    s[3]=z0-zMinus+(s[7]-z0)*sz
  end
  for i=1,#shape.faces do
    local f=shape.faces[i]
    if not f[11] then
      f[11],f[12],f[13]=f[2],f[5],f[8] -- preserve V264 Y cache
      f[14],f[15],f[16]=f[1],f[4],f[7]
      f[17],f[18],f[19]=f[3],f[6],f[9]
    end
    f[1]=x0-xMinus+(f[14]-x0)*sx
    f[4]=x0-xMinus+(f[15]-x0)*sx
    f[7]=x0-xMinus+(f[16]-x0)*sx
    f[2]=y0-yMinus+(f[11]-y0)*sy
    f[5]=y0-yMinus+(f[12]-y0)*sy
    f[8]=y0-yMinus+(f[13]-y0)*sy
    f[3]=z0-zMinus+(f[17]-z0)*sz
    f[6]=z0-zMinus+(f[18]-z0)*sz
    f[9]=z0-zMinus+(f[19]-z0)*sz
    local cx=(f[1]+f[4]+f[7])/3
    local cy=(f[2]+f[5]+f[8])/3
    local cz=(f[3]+f[6]+f[9])/3
    local r2=0
    for k=1,9,3 do
      local dx,dy,dz=f[k]-cx,f[k+1]-cy,f[k+2]-cz
      r2=max(r2,dx*dx+dy*dy+dz*dz)
    end
    f[10]=sqrt(r2)
  end
  shape.predictedRightExtension=xPlus
  shape.predictedLeftExtension=xMinus
  shape.predictedFrontExtension=yPlus
  shape.predictedRearExtension=yMinus
  shape.predictedTopExtension=zPlus
  shape.predictedBottomExtension=zMinus
end
function M.setGhostLengthwiseExtension(shape,front,rear)
  return M.setGhostDirectionalExtension(shape,0,0,front,rear,0,0)
end

-- The worker's translated worldBoxes are the contact authority. No
-- inverse-offset probe or cooldown masks intersections with the green boxes.
function M.clearAtlasComponents(shape)
  if not shape then return end
  shape.atlasParts=nil
  shape.atlasRadius=shape.atlasBaseRadius
end
function M.setAtlasComponents(shape,packet)
  if not shape or not shape.atlasSpheres or not packet then return end
  local geometry,frames=packet[1],packet[2]
  local parts=shape.atlasParts
  if geometry then
    parts={}
    for i,variants in ipairs(geometry) do
      parts[i]={variants=variants,localSpheres={},count=0,radius=0}
    end
    shape.atlasParts=parts
  end
  if not parts then return end
  for _,row in ipairs(frames) do
    local part=parts[row[1]]
    local variant=row[2]
    if variant==0 then
      part.count,part.radius=0,0
    else
      local src,dst=part.variants[variant],part.localSpheres
      local extent=0
      for i,sp in ipairs(src) do
        local x,y,z=sp[1],sp[2],sp[3]
        local a=row[3]+row[6]*x+row[9]*y+row[12]*z
        local b=row[4]+row[7]*x+row[10]*y+row[13]*z
        local c=row[5]+row[8]*x+row[11]*y+row[14]*z
        local radius=sp[4]*row[15]
        local w=dst[i]
        if not w then w={};dst[i]=w end
        w[1],w[2],w[3],w[4]=a,b,c,radius
        extent=max(extent,sqrt(a*a+b*b+c*c)+radius)
      end
      part.count,part.radius=#src,extent
    end
  end
  local radius=shape.atlasBaseRadius
  for _,part in ipairs(parts) do radius=max(radius,part.radius) end
  shape.atlasRadius=radius
end
function M.atlasSurfaceWorld(shape,pose)
  local src=shape.atlasSpheres
  if not src then return shape.worldSpheres end
  local dst=shape.atlasWorldSpheres
  if not dst then dst={};shape.atlasWorldSpheres=dst end
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  for i=1,#src do
    local s=src[i];local w=dst[i]
    if not w then w={0,0,0,s[4]};dst[i]=w end
    local x,y,z=s[1],s[2],s[3]
    w[1]=p.x+r.x*x+f.x*y+u.x*z
    w[2]=p.y+r.y*x+f.y*y+u.y*z
    w[3]=p.z+r.z*x+f.z*y+u.z*z
  end
  -- Current suspension/support poses are already transformed by M.transform.
  local n,base=#src,#shape.spheres
  local parts=shape.atlasParts
  if parts then
    local storage=shape.atlasComponentWorld
    if not storage then storage={};shape.atlasComponentWorld=storage end
    local k=0
    for _,part in ipairs(parts) do
      for i=1,part.count do
        local s=part.localSpheres[i]
        k=k+1;n=n+1
        local w=storage[k]
        if not w then w={};storage[k]=w end
        local x,y,z=s[1],s[2],s[3]
        w[1]=p.x+r.x*x+f.x*y+u.x*z
        w[2]=p.y+r.y*x+f.y*y+u.y*z
        w[3]=p.z+r.z*x+f.z*y+u.z*z
        w[4]=s[4];dst[n]=w
      end
    end
  end
  for i=1,#shape.pairSpheres do dst[n+i]=shape.worldSpheres[base+i] end
  for i=#dst,n+#shape.pairSpheres+1,-1 do dst[i]=nil end
  return dst
end
function M.atlasRigidContacts(shape,atlas,out,sweepX,sweepY,sweepZ,squish,pose)
  return M.atlasBoxContacts(shape,atlas.shape,out,sweepX,sweepY,sweepZ,squish,pose and M.atlasSurfaceWorld(shape,pose))
end
-- V317: reuse the existing robust primitive helpers for experimental live triangles.
M.closestTri=closestTri
M.addContact=addContact
return M
