-- V278: static-world sampling against existing Rockstar COL physical spheres.
-- Old V189 surface normal / swept-ray approach; no legacy compound sphere generator.
-- World queries run ONLY in GE Lua; worker receives contact planes as numeric rows.
local M={}
local terraEnvironment=require("envTraffic/bridge/terraEnvironment")
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local plans=setmetatable({},{__mode='k'})
local counters={samples=0,rays=0,hits=0,uncertain=0,sweeps=0,contacts=0,groundRejected=0,slopeRejected=0,predicted=0,planeReconstructed=0,angleContacts=0,ownershipRejected=0,oneAxisRampRecovered=0,oneAxisRampOwned=0,verifiedRampNormals=0,verifiedTwoAxis=0,verifiedRampOwned=0,verifiedRampRejected=0,airplaneShallowTerrainRejected=0,shallowTerrainRejected=0}
local function cast(ox,oy,oz,dx,dy,dz,reach)
  -- Raw hit observation belongs to Terra; vehicle probe selection remains here.
  counters.rays=counters.rays+1
  return terraEnvironment.castStaticRay(ox,oy,oz,dx,dy,dz,reach)
end
local function point(s,x,y,z)
  local p,r,f,u=s.pos,s.right,s.forward,s.up
  return p.x+r.x*x+f.x*y+u.x*z,
         p.y+r.y*x+f.y*y+u.y*z,
         p.z+r.z*x+f.z*y+u.z*z
end
local function previousPoint(s,x,y,z)
  -- The previous sample's orientation is required for a turning chassis.
  local r,f,u=s.right,s.forward,s.up
  return s.x+r.x*x+f.x*y+u.x*z,
         s.y+r.y*x+f.y*y+u.y*z,
         s.z+r.z*x+f.z*y+u.z*z
end
function M.snapshotPose(s,into)
  into=into or {right={},forward={},up={}}
  into.x,into.y,into.z=s.pos.x,s.pos.y,s.pos.z
  local a,b=s.right,into.right
  b.x,b.y,b.z=a.x,a.y,a.z
  a,b=s.forward,into.forward
  b.x,b.y,b.z=a.x,a.y,a.z
  a,b=s.up,into.up
  b.x,b.y,b.z=a.x,a.y,a.z
  return into
end
-- One-time selector: find source spheres closest to each collision face at
-- each height / lateral position. No new spheres and no runtime hull fit.
local function planFor(col)
  local cached=plans[col]
  if cached and cached.sphereCount==#col.spheres and cached.revision==col.planRevision then return cached end
  local spheres=col.spheres
  local zmin,zmax=math.huge,-math.huge
  for i=1,#spheres do
    local s=spheres[i]; zmin=min(zmin,s[3]);zmax=max(zmax,s[3])
  end
  local middle=(zmin+zmax)*0.5
  local plan={}
  local minX,maxX,minY,maxY=math.huge,-math.huge,math.huge,-math.huge
  for i=1,#spheres do
    local s=spheres[i]
    minX,maxX=min(minX,s[1]),max(maxX,s[1])
    minY,maxY=min(minY,s[2]),max(maxY,s[2])
  end
  for face=1,4 do
    for level=1,2 do
      -- Side-first impacts against short TSStatics need a mid-body sample,
      -- not just the front/rear endpoints of the car's side.
      for across=1,(face>2 and 3 or 2) do
        local index,best=nil,-math.huge
        for i=1,#spheres do
          local s=spheres[i]
          local outward=face==1 and -s[2] or face==2 and s[2] or face==3 and -s[1] or s[1]
          local side=face<=2 and s[1] or s[2]
          local low,high=face<=2 and minX or minY,face<=2 and maxX or maxY
          local target=across==1 and low or across==2 and (face<=2 and high or (low+high)*.5) or high
          local sidePenalty=abs(side-target)*.85
          local heightPenalty=(level==1 and s[3]>middle or level==2 and s[3]<middle) and (zmax-zmin)*.55 or 0
          local score=outward+s[4]-sidePenalty-heightPenalty
          if score>best then best=score;index=i end
        end
        if index then
          local duplicate=false
          for j=1,#plan do
            if plan[j][1]==index and plan[j][2]==face then duplicate=true;break end
          end
          if not duplicate then plan[#plan+1]={index,face} end
        end
      end
    end
  end
  -- The rare no-contact fallback only considers authored spheres that the
  -- ordinary face plan did not use. Cache that invariant once per COL model.
  local chosen={}
  for i=1,#plan do chosen[plan[i][1]]=true end
  local unselected={}
  local sumZ=0
  for i=1,#spheres do
    sumZ=sumZ+spheres[i][3]
    if not chosen[i] then unselected[#unselected+1]=i end
  end
  plan.unselected=unselected
  -- Four underside probes from existing authored spheres. They are used
  -- only where the chassis pitches/rolls steeply enough that heightmap
  -- support stops being a reliable collision boundary.
  local under={}
  for quadrant=1,4 do
    local index,best=nil,math.huge
    for i=1,#spheres do
      local sp=spheres[i]
      local q=(sp[1]>=0 and 1 or 2)+(sp[2]>=0 and 0 or 2)
      local h=sp[3]-sp[4]
      if q==quadrant and h<best then best=h;index=i end
    end
    if index then
      local duplicate=false
      for j=1,#under do if under[j]==index then duplicate=true;break end end
      if not duplicate then under[#under+1]=index end
    end
  end
  plan.underside=under
  plan.midZ=sumZ/#spheres
  plan.sphereCount=#spheres
  plan.revision=col.planRevision
  plans[col]=plan
  return plan
end
function M.prepareShape(shape)
  if #shape.spheres>0 then planFor(shape) end
end
-- Terra owns the multi-ray contact-plane geometry; this adapter keeps
-- legacy EnvTraffic counters accurate without duplicating normal math.
local function queryPlaneEvidence(ox,oy,oz,dx,dy,dz,distance,reach)
  local before=terraEnvironment.getRayCount()
  local nx,ny,nz,hx,hy,hz,quality=terraEnvironment.reconstructContactNormal(
    ox,oy,oz,dx,dy,dz,distance,reach)
  counters.rays=counters.rays+terraEnvironment.getRayCount()-before
  if nx then counters.planeReconstructed=counters.planeReconstructed+1 end
  return nx,ny,nz,hx,hy,hz,quality
end

-- Only a verified *nearby* support plane can own an approaching ray hit.
-- Height coincidence alone cannot classify a steep wall/overhang as floor.
-- When a sparse one-axis fit faces directly against established steep ground,
-- retain V285's guard against the known backwards-facing fake wall plane.
local function ownedByGround(nx,ny,nz,hx,hy,hz,ground,quality)
  if not ground or not ground.nz or ground.nz<.18 then return nil end
  local dx,dy,dz=hx-ground.x,hy-ground.y,hz-ground.z
  local lateral=dx*dx+dy*dy
  local normalDot=nx*ground.nx+ny*ground.ny+nz*ground.nz
  local planeOffset=dx*ground.nx+dy*ground.ny+dz*ground.nz
  if normalDot>.91 and lateral<3.24 and abs(planeOffset)<.23 then
    return 'verified_ground_owns_same_plane',normalDot,planeOffset
  end
  if quality=='one_axis' and ground.nz<.85 and normalDot<-.80
    and lateral<9 and abs(dz)<1.25 then
    return 'same_ramp_opposite_wall_normal',normalDot,planeOffset
  end
  return nil,normalDot,planeOffset
end

-- V290: a front/underside sphere can raycast a real ramp while its
-- reconstructed normal points *into* the ramp. This is NOT limited to the
-- one-axis fallback: two-axis fits can also be reversed on an inside-to-
-- outside ray. Validate an ambiguous contact against continuous, independent
-- height geometry BEFORE it is packed for the speculative collision solver.
-- Only LOW authored spheres with a FRESH nearby verified ground reference are
-- eligible. Real walls and ceilings without that same height layer survive.
local function verifiedLocalHeight(x,y,topZ)
  local h=not terraEnvironment.isHole(x,y) and terraEnvironment.getSurfaceHeightBelow(x,y,topZ) or nil
  if type(h)=='number' and h==h and h>-1e10 and h<=topZ+.02 then return h end
end
local function validateLowRamp(s,row,hx,hy,hz,ox,oy,oz,nx,ny,nz,ground,diag)
  if not ground or not ground.nz or ground.nz<.18 then return nil,nil,nil,'no_ground_reference' end
  local comz=s.centreOfMass and s.centreOfMass.z or 0
  if row[3]-row[4]-comz>.22 then return nil,nil,nil,'not_low_authored_sphere' end
  local px,py=hx-ground.x,hy-ground.y
  local lateral=px*px+py*py
  -- An approaching contact can be 2-5 m beyond the wheel support at 100+
  -- km/h. V289's 3 m limit rejected the first failure *before* impact.
  if lateral>36 then return nil,nil,nil,'outside_reachable_support_corridor' end
  -- Terra owns engine availability; an absent query remains unverified.
  local approximateAgreement=nx*ground.nx+ny*ground.ny+nz*ground.nz
  if approximateAgreement>.92 then return nil,nil,nil,'original_agrees_with_ground' end
  -- Query from a consistent height above both endpoints; the verified wheel
  -- layer must remain identifiable under the contact. Prevent cross-layer
  -- claims against a bridge, tunnel roof or separate raised platform.
  local top=max(hz,ground.z)+.24
  local reference=verifiedLocalHeight(ground.x,ground.y,top)
  if not reference or abs(reference-ground.z)>.23 then
    return nil,nil,nil,'different_reference_height_layer' end
  local center=verifiedLocalHeight(hx,hy,top)
  if not center or abs(center-hz)>.14 then
    return nil,nil,nil,'hit_not_on_upward_height_surface' end
  local e=.12
  local xp,xm=verifiedLocalHeight(hx+e,hy,top),verifiedLocalHeight(hx-e,hy,top)
  local yp,ym=verifiedLocalHeight(hx,hy+e,top),verifiedLocalHeight(hx,hy-e,top)
  if not xp or not xm or not yp or not ym then return nil,nil,nil,'incomplete_local_height_patch' end
  if max(abs(xp-center),abs(xm-center),abs(yp-center),abs(ym-center))>.47 then
    return nil,nil,nil,'discontinuous_local_height_patch' end
  local gx,gy=-(xp-xm)/(2*e),-(yp-ym)/(2*e)
  local gradient=sqrt(gx*gx+gy*gy)
  -- For a flat road just beneath a REAL vertical obstacle, height coincidence
  -- cannot prove the ray hit the road rather than the obstacle's lower edge.
  if gradient<.065 then return nil,nil,nil,'no_rising_surface_gradient' end
  local norm=sqrt(1+gradient*gradient)
  local rx,ry,rz=gx/norm,gy/norm,1/norm
  if rz<.18 then return nil,nil,nil,'height_patch_nearly_vertical' end
  local supportAgree=rx*ground.nx+ry*ground.ny+rz*ground.nz
  if supportAgree<.69 then return nil,nil,nil,'normal_disagrees_with_support' end
  local normalAgree=nx*rx+ny*ry+nz*rz
  if normalAgree>.82 then return nil,nil,nil,'original_normal_already_valid' end
  -- A solid wall or step can still stand at the end of an incline. Require a
  -- traversable height progression from the supported wheel position to the
  -- ray hit, rather than allowing proximity/height coincidence alone.
  local mx,my=(ground.x+hx)*.5,(ground.y+hy)*.5
  local mid=verifiedLocalHeight(mx,my,top)
  if not mid then return nil,nil,nil,'missing_intermediate_height' end
  local interpolationError=abs(mid-(reference+center)*.5)
  if interpolationError>.20+.035*sqrt(lateral) then
    return nil,nil,nil,'discontinuous_ground_path' end
  -- A second intermediate point catches a step face next to a smooth wheel
  -- surface. It also works when a ramp is rising during a 100ms sample gap.
  local qx,qy=ground.x+px*.75,ground.y+py*.75
  local threeQuarter=verifiedLocalHeight(qx,qy,top)
  if not threeQuarter or abs(threeQuarter-(reference*.25+center*.75))>.21+.04*sqrt(lateral) then
    return nil,nil,nil,'discontinuous_near_hit_path' end
  if not diag then return rx,ry,rz,center end
  local originHeight=verifiedLocalHeight(ox,oy,top)
  local originGap=originHeight and oz-originHeight
  return rx,ry,rz,center,{
    groundReferenceHeightM=reference,surfaceHeightAtHit=center,
    midSurfaceHeightM=mid,threeQuarterSurfaceHeightM=threeQuarter,
    normalAgreement=normalAgree,verifiedSupportAgreement=supportAgree,
    hitToGroundReferenceDistanceM=sqrt(lateral),
    groundPathInterpolationErrorM=interpolationError,
    rayOriginSurfaceGapM=originGap,gradient=gradient
  }
end

-- V442: identify the surface by verified geometry, not solely by TerrainBlock.
-- BeamNG's/Terra's static ray API currently returns a distance, NOT the
-- object ID. Consequently, inferred surface provenance is NOT hit object identity.
-- Static floors (GroundPlane/TSStatic/StaticShape) can pass the same shallow
-- patch check; geometry at a wall-floor junction must pass an extra wall test.
local function shallowSurfaceAt(hx,hy,hz,ox,oy,oz,dx,dy,dz,reach,diag)
  local cell=terraEnvironment.getTerrainCell(hx,hy)
  local terrain=cell and cell.status=='material'
  if cell and cell.status=='hole' then return nil,nil,nil,'terrain_hole' end
  if terraEnvironment.isHole(hx,hy) then return nil,nil,nil,'terrain_hole' end
  local source=terrain and 'TerrainBlock' or 'static_height_surface'
  local e=.20
  local top=hz+.35
  local h=terraEnvironment.getSurfaceHeightBelow(hx,hy,top)
  if type(h)~='number' or h~=h or h<=-1e10 or h>top+.02 or abs(h-hz)>.10 then return nil,nil,nil,'height_mismatch' end
  local xp=verifiedLocalHeight(hx+e,hy,top)
  local xm=verifiedLocalHeight(hx-e,hy,top)
  local yp=verifiedLocalHeight(hx,hy+e,top)
  local ym=verifiedLocalHeight(hx,hy-e,top)
  if not xp or not xm or not yp or not ym then return nil,nil,nil,'patch_incomplete' end
  if max(abs(xp-h),abs(xm-h),abs(yp-h),abs(ym-h))>.24 then
    return nil,nil,nil,'patch_discontinuous' end
  local gx=(xp-xm)/(2*e)
  local gy=(yp-ym)/(2*e)
  local gradient2=gx*gx+gy*gy
  if gradient2>=1 then return nil,nil,nil,'slope_at_least_45deg' end
  -- The downward height query may see a FLAT FLOOR under a REAL wall.
  -- Reject only if the original static ray does not continue seeing the same
  -- obstruction after raising its origin by 35 cm. A wall at that position
  -- typically survives the vertical shift, while a floor does not.
  -- A near-vertical ray already samples the floor directly; no wall test.
  if abs(dz)<.65 then
    local raised=cast(ox,oy,oz+.35,dx,dy,dz,reach)
    local originalDist=(hx-ox)*dx+(hy-oy)*dy+(hz-oz)*dz
    if raised and abs(raised-originalDist)<.22 then
      return nil,nil,nil,'raised_ray_confirms_obstacle'
    end
    -- If the raised ray is blocked at a DIFFERENT distance we cannot prove
    -- the hit was floor-only; conservatively retain the original contact.
    if raised and raised<originalDist+.22 then
      return nil,nil,nil,'raised_ray_ambiguous_obstacle'
    end
  end
  return 1/sqrt(1+gradient2),h,source,'verified_shallow_surface'
end

-- Optional diagnostic provenance. Never equate a height-query provider with
-- the object the *horizontal* ray hit, because native static rays lack IDs.
local function hitClassEvidence(hx,hy,hz)
  local cell=terraEnvironment.getTerrainCell(hx,hy)
  local terrain=cell and cell.status=='material'
  return {
    hitObjectClass='unavailable',
    hitObjectClassReason='Terra static ray returns distance only; no hit object ID',
    surfaceClassCandidate=terrain and 'TerrainBlock' or 'unknown_static_surface',
    surfaceClassConfidence=terrain and 'terrain_cell_at_coordinates_not_hit_identity' or 'unresolved'
  }
end

local function tryRay(out,s,row,x,y,z,ox,oy,oz,dx,dy,dz,reach,swept,diag,sphereId,face,ground,rows,geometryOnly)
  local length=sqrt(dx*dx+dy*dy+dz*dz)
  if length<.001 then return end
  dx,dy,dz=dx/length,dy/length,dz/length
  local dist=cast(ox,oy,oz,dx,dy,dz,reach)
  if not dist then
    if diag then diag('world_probe',{sphere=sphereId,face=face,swept=swept,origin={ox,oy,oz},
      direction={dx,dy,dz},reachM=reach,reason='ray_miss'}) end
    return
  end
  local nx,ny,nz,hx,hy,hz,quality=queryPlaneEvidence(ox,oy,oz,dx,dy,dz,dist,reach)
  if not nx then
    counters.uncertain=counters.uncertain+1
    if diag then diag('world_probe',{sphere=sphereId,face=face,swept=swept,origin={ox,oy,oz},
      direction={dx,dy,dz},reachM=reach,rayDistanceM=dist,
      -- Normal may be present when rejected for a grazing incidence.
      reconstructedNormal=nz and {nz,hx,hy} or nil,
      planeQuality=hz,reason=ny or 'insufficient_hits_for_normal'}) end
    return
  end
  -- V290: every contradictory low-chassis plane is eligible for independent
  -- surface validation, INCLUDING two-axis normals and distant speculative
  -- planes. Validate at sample time, before a packet can become active later.
  local originalNormal,verifiedInfo,validationReason,surfaceDecision,reconciled
  if geometryOnly then
    -- The fragment downward rays own upward-facing support planes.
    if nz>.55 then return end
  else
    if ground and row[3]-row[4]-(s.centreOfMass and s.centreOfMass.z or 0)<=.22 then
      local rx,ry,rz,heightOrReason,info=validateLowRamp(
        s,row,hx,hy,hz,ox,oy,oz,nx,ny,nz,ground,diag)
      if rx then
        reconciled=true
        if diag then originalNormal={nx,ny,nz};verifiedInfo=info end
        nx,ny,nz=rx,ry,rz
        hz=heightOrReason
        counters.verifiedRampNormals=counters.verifiedRampNormals+1
        if quality=='one_axis' then
          counters.oneAxisRampRecovered=counters.oneAxisRampRecovered+1
        else
          counters.verifiedTwoAxis=counters.verifiedTwoAxis+1
        end
        if diag then diag('world_normal_reconciliation',{
          sphere=sphereId,face=face,swept=swept,planeQuality=quality,
          originalNormal=originalNormal,verifiedNormal={nx,ny,nz},
          groundNormal={ground.nx,ground.ny,ground.nz},
          hit={hx,hy,hz},rayOrigin={ox,oy,oz},
          groundPlaneDistanceM=(hx-ground.x)*ground.nx+
            (hy-ground.y)*ground.ny+(hz-ground.z)*ground.nz,
          decision='recovered_verified_ramp_normal',
          originalPlaneQuality=quality,verification=verifiedInfo,
          normalAgreement=verifiedInfo.normalAgreement,
          surfaceHeightAtHit=verifiedInfo.surfaceHeightAtHit}) end
      else
        validationReason=heightOrReason
        counters.verifiedRampRejected=counters.verifiedRampRejected+1
        if diag then diag('world_normal_validation',{
          sphere=sphereId,face=face,swept=swept,planeQuality=quality,
          originalNormal={nx,ny,nz},hit={hx,hy,hz},
          rayOrigin={ox,oy,oz},groundNormal={ground.nx,ground.ny,ground.nz},
          reason=validationReason,decision='keep_original_world_contact'}) end
      end
    end
    -- Ownership compares the now independently verified normal against nearby
    -- support. If the ground solver already owns this surface, don't add a
    -- second wall constraint. Otherwise KEEP the recovered plane to prevent
    -- real penetration at authored spheres beyond the four ground supports.
    local ownership,agreement,planeOffset=ownedByGround(nx,ny,nz,hx,hy,hz,ground,quality)
    if ownership then
      if reconciled then
        counters.verifiedRampOwned=counters.verifiedRampOwned+1
        if quality=='one_axis' then counters.oneAxisRampOwned=counters.oneAxisRampOwned+1 end
      end
      counters.groundRejected=counters.groundRejected+1
      counters.ownershipRejected=counters.ownershipRejected+1
      if diag then diag('world_probe',{sphere=sphereId,face=face,swept=swept,
        hit={hx,hy,hz},normal={nx,ny,nz},planeQuality=quality,
        groundNormal={ground.nx,ground.ny,ground.nz},
        groundPlaneDistanceM=planeOffset,normalAgreement=agreement,
        originalNormal=originalNormal,
        surfaceHeightAtHit=verifiedInfo and verifiedInfo.surfaceHeightAtHit,
        verification=verifiedInfo,normalValidationReason=validationReason,
        reason=ownership}) end
      return
    end
    -- The respective ground/support solver owns shallow terrain. Use a separately sampled terrain patch,
    -- never the potentially bogus wall normal reconstructed from static rays.
    -- Passing this check vetoes only the additional static-wall constraint.
    local surfaceNz,surfaceH,surfaceProvider
    surfaceNz,surfaceH,surfaceProvider,surfaceDecision=shallowSurfaceAt(
      hx,hy,hz,ox,oy,oz,dx,dy,dz,reach,diag)
    if surfaceNz then
      counters.groundRejected=counters.groundRejected+1
      counters.shallowTerrainRejected=counters.shallowTerrainRejected+1
      counters.airplaneShallowTerrainRejected=counters.shallowTerrainRejected
      if diag then
        local identity=hitClassEvidence(hx,hy,hz)
        diag('world_probe',{sphere=sphereId,face=face,swept=swept,
          hit={hx,hy,hz},normal={nx,ny,nz},planeQuality=quality,
          surfaceNormalZ=surfaceNz,surfaceHeight=surfaceH,
          verifiedSurfaceProvider=surfaceProvider,
          hitObjectClass=identity.hitObjectClass,
          hitObjectClassReason=identity.hitObjectClassReason,
          surfaceClassCandidate=identity.surfaceClassCandidate,
          surfaceClassConfidence=identity.surfaceClassConfidence,
          reason='shallow_surface_below_45deg'})
      end
      return
    end
    -- Flat upward-facing road surfaces are already handled by suspension and
    -- authored underside support, even during hard bottom-outs when a wheel
    -- sample is temporarily unavailable. Do not claim inclined or downward
    -- planes via a generic 'height at hit' query. That used to eat overhangs.
    if nz>.88 then
      local h=not terraEnvironment.isHole(hx,hy) and terraEnvironment.getSurfaceHeightBelow(hx,hy,hz+.34) or nil
      if type(h)=='number' and h==h and abs(h-hz)<.18 then
        counters.groundRejected=counters.groundRejected+1
        if diag then diag('world_probe',{sphere=sphereId,face=face,swept=swept,
          hit={hx,hy,hz},normal={nx,ny,nz},planeQuality=quality,
          groundHeight=h,reason='flat_ground_owned_by_suspension'}) end
        return
      end
    end
  end
  if abs(nz)>.48 then counters.angleContacts=counters.angleContacts+1 end
  local r=row[4]
  local rr,ff,uu=s.right,s.forward,s.up
  local lnx=rr.x*nx+rr.y*ny+rr.z*nz
  local lny=ff.x*nx+ff.y*ny+ff.z*nz
  local lnz=uu.x*nx+uu.y*ny+uu.z*nz
  local lx,ly,lz=row[1]-r*lnx,row[2]-r*lny,row[3]-r*lnz
  local wx,wy,wz=point(s,lx,ly,lz)
  local plane=nx*hx+ny*hy+nz*hz+.012
  local depth=plane-(nx*wx+ny*wy+nz*wz)
  -- Preserve a verified upcoming wall plane for the physics worker. In V279
  -- contacts more than 45 mm away were discarded, forcing collision recovery
  -- after integration. This is still a ray hit on REAL static geometry, not a
  -- guessed plane, and uses the same authored sphere surface as normal contact.
  -- The horizon is bounded by the actual ray reach, never infinite.
  local horizon=max(.045,reach-r+.035)
  if depth < -horizon or depth>1.25 then
    if diag then diag('world_probe',{sphere=sphereId,face=face,swept=swept,
      hit={hx,hy,hz},normal={nx,ny,nz},planeQuality=quality,depthM=depth,horizonM=horizon,
      reason=depth>1.25 and 'depth_over_limit' or 'outside_prediction_horizon'}) end
    return
  end
  if depth<-.045 then counters.predicted=counters.predicted+1 end
  -- Dedup adjacent COL spheres touching the same wall, not their actual
  -- authored geometry. This prevents multiplying impulse by primitive count.
  for i=1,#out do
    local hit=out[i]
    local ax,ay,az=lx-hit[8],ly-hit[9],lz-hit[10]
    if ax*ax+ay*ay+az*az<.23 and nx*hit[1]+ny*hit[2]+nz*hit[3]>.94 then
      if depth>hit[4] then
        hit[1],hit[2],hit[3],hit[4]=nx,ny,nz,depth
        hit[5],hit[6],hit[7]=wx-s.pos.x,wy-s.pos.y,wz-s.pos.z
        hit[8],hit[9],hit[10],hit[11],hit[12]=lx,ly,lz,plane,sphereId
      end
      if diag then diag('world_probe',{sphere=sphereId,face=face,swept=swept,
        hit={hx,hy,hz},normal={nx,ny,nz},planeQuality=quality,depthM=depth,reason='deduped'}) end
      return
    end
  end
  if #out>=8 then
    if diag then diag('world_probe',{sphere=sphereId,face=face,swept=swept,
      hit={hx,hy,hz},normal={nx,ny,nz},planeQuality=quality,depthM=depth,reason='contact_capacity_8'}) end
    return
  end
  local index=#out+1
  local h=rows and rows[index] or {}
  h[1],h[2],h[3],h[4]=nx,ny,nz,depth
  h[5],h[6],h[7]=wx-s.pos.x,wy-s.pos.y,wz-s.pos.z
  h[8],h[9],h[10],h[11],h[12]=lx,ly,lz,plane,sphereId
  out[index]=h
  if diag then diag('world_probe',{sphere=sphereId,face=face,swept=swept,
    origin={ox,oy,oz},direction={dx,dy,dz},reachM=reach,rayDistanceM=dist,
    hit={hx,hy,hz},normal={nx,ny,nz},planeQuality=quality,depthM=depth,
    localSurface={lx,ly,lz},plane=plane,
    originalNormal=originalNormal,
    surfaceHeightAtHit=verifiedInfo and verifiedInfo.surfaceHeightAtHit,
    verification=verifiedInfo,normalValidationReason=validationReason,
    shallowSurfaceDecision=surfaceDecision,
    hitObjectClass='unavailable',
    hitObjectClassReason='Terra static ray returns distance only; no hit object ID',
    surfaceClassCandidate=(function()
      local c=terraEnvironment.getTerrainCell(hx,hy)
      return c and c.status=='material' and 'TerrainBlock' or 'unknown_static_surface'
    end)(),
    normalReconciled=reconciled==true,
    reason=depth<0 and 'predicted_contact' or 'penetrating_contact'}) end
  counters.hits=counters.hits+1
  if swept then counters.sweeps=counters.sweeps+1 end
end
function M.newContactBuffer()
  return {hits={},rows={{},{},{},{},{},{},{},{}}}
end
function M.sample(state,col,previous,diag,ground,buffer,geometryOnly)
  local hits=buffer and buffer.hits or {}
  local rows=buffer and buffer.rows
  for i=#hits,1,-1 do hits[i]=nil end
  if not terraEnvironment.hasStaticRays() or not col or not col.spheres or #col.spheres==0 then return hits end
  counters.samples=counters.samples+1
  local v=state.moveSpeed
  local vx,vy,vz=v.x*50,v.y*50,v.z*50
  local velocity=sqrt(vx*vx+vy*vy+vz*vz)
  local t=state.turnSpeed
  local spinning=col.rotorActive or (t and (abs(t.x)+abs(t.y)+abs(t.z))>.005)
  if velocity<.12 and not spinning then
    if diag then diag('world_sample',{reason='stationary_skipped',velocityMps=velocity}) end
    return hits
  end
  local plan=planFor(col)
  local right,forward=state.right,state.forward
  local projectedR=vx*right.x+vy*right.y+vz*right.z
  local projectedF=vx*forward.x+vy*forward.y+vz*forward.z
  local motionX,motionY,motionZ=0,0,0
  if velocity>.5 then motionX,motionY,motionZ=vx/velocity,vy/velocity,vz/velocity end
  for i=1,#plan do
    local choice=plan[i]
    local face=choice[2]
    local approach=face==1 and -projectedF or face==2 and projectedF or face==3 and -projectedR or projectedR
    -- Sample all four faces while spinning, otherwise only outward-facing
    -- surfaces reachable by actual velocity. No idle scene query sweep.
    if spinning or approach>max(.10,velocity*.06) then
      local row=col.spheres[choice[1]]
      local x,y,z=point(state,row[1],row[2],row[3])
      local dx,dy,dz=face==1 and -forward.x or face==2 and forward.x or face==3 and -right.x or right.x,
                     face==1 and -forward.y or face==2 and forward.y or face==3 and -right.y or right.y,
                     face==1 and -forward.z or face==2 and forward.z or face==3 and -right.z or right.z
      -- Include a complete 10 Hz GE sampling interval plus one 30 Hz
      -- integration step. The old 2.8 m cap was shorter than 100 ms of travel
      -- above ~100 km/h and could not protect the upcoming wall contact.
      local reach=row[4]+.09+min(12,max(0,approach)*.145)
      tryRay(hits,state,row,x,y,z,x,y,z,dx,dy,dz,reach,false,diag,choice[1],face,ground,rows,geometryOnly)
      -- Probe the actual travel direction when it is oblique to the chosen
      -- vehicle face. Face-only rays miss diagonal side/corner strikes.
      if velocity>.5 and #hits<8 then
        if motionX*dx+motionY*dy+motionZ*dz<.94 then
          tryRay(hits,state,row,x,y,z,x,y,z,motionX,motionY,motionZ,
            row[4]+.09+min(12,velocity*.145),false,diag,choice[1],face,ground,rows,geometryOnly)
        end
      end
      if previous and #hits<8 and (velocity>5 or spinning) then
        local px,py,pz=previousPoint(previous,row[1],row[2],row[3])
        local sx,sy,sz=x-px,y-py,z-pz
        local travel=sqrt(sx*sx+sy*sy+sz*sz)
        -- Sweep the true previous-to-current sphere path including vertical
        -- travel; verified upward road planes are excluded above, not all
        -- inclined contacts indiscriminately.
        if travel>.08 and travel<12 then
          tryRay(hits,state,row,x,y,z,px,py,pz,sx,sy,sz,travel+row[4]+.10,true,diag,choice[1],face,ground,rows,geometryOnly)
        end
      end
    end
  end
  -- A car climbing a nearly vertical halfpipe travels *tangent* to the
  -- track. Its forward rays can therefore miss the very surface supporting
  -- the belly. Probe existing lowest authored spheres along the body's -up
  -- direction once it leans significantly away from horizontal. This is
  -- a collision query, not a second ground-impulse solver; matching verified
  -- support contacts are discarded by the ownership checks above.
  local undersideRays=0
  if abs(state.up.z)<.90 and velocity>.12 and #hits<8 then
    local up=state.up
    local dx,dy,dz=-up.x,-up.y,-up.z
    local inward=max(0,vx*dx+vy*dy+vz*dz)
    for k=1,#plan.underside do
      if #hits>=8 then break end
      local index=plan.underside[k]
      local row=col.spheres[index]
      local x,y,z=point(state,row[1],row[2],row[3])
      local reach=row[4]+.10+min(2,max(.30,inward*.145))
      tryRay(hits,state,row,x,y,z,x,y,z,dx,dy,dz,reach,
        false,diag,index,5,ground,rows,geometryOnly)
      undersideRays=undersideRays+1
    end
  end
  -- The four face plans do not always cover the center of a narrow cube.
  -- If all planned rays missed, try up to two *other authored* spheres aligned
  -- with actual horizontal motion. This never generates synthetic hull spheres
  -- or assumes that a ray miss proves the object has no collision mesh.
  local fallbackRays=0
  if #hits==0 and velocity>3 then
    local bestA,bestB,scoreA,scoreB=nil,nil,-math.huge,-math.huge
    local spheres=col.spheres
    local unselected=plan.unselected
    local up=state.up
    local sr=right.x*motionX+right.y*motionY
    local sf=forward.x*motionX+forward.y*motionY
    local su=up.x*motionX+up.y*motionY+motionZ
    for k=1,#unselected do
      local i=unselected[k]
      local sp=spheres[i]
      local score=sp[1]*sr+sp[2]*sf+sp[3]*su+sp[4]-.35*abs(sp[3]-plan.midZ)
      if score>scoreA then bestB,scoreB=bestA,scoreA;bestA,scoreA=i,score
      elseif score>scoreB then bestB,scoreB=i,score end
    end
    for k=1,2 do
      local index=k==1 and bestA or bestB
      if index then
        local sp=spheres[index]
        local x,y,z=point(state,sp[1],sp[2],sp[3])
        local reach=sp[4]+.09+min(12,velocity*.145)
        tryRay(hits,state,sp,x,y,z,x,y,z,motionX,motionY,motionZ,reach,false,diag,index,0,ground,rows,geometryOnly)
        fallbackRays=fallbackRays+1
      end
    end
  end
  counters.contacts=counters.contacts+#hits
  if diag then diag('world_sample',{reason='sample_completed',velocityMps=velocity,
    previousPose=previous and {previous.x,previous.y,previous.z} or nil,
    contacts=#hits,authoredSphereCount=#col.spheres,eligibleFaceProbes=#plan,
    authoredFallbackRays=fallbackRays,authoredUndersideRays=undersideRays}) end
  return hits
end
function M.getStats() return counters end
return M
