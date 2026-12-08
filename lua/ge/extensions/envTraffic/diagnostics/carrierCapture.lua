-- Opt-in GE-only carrier alignment forensic trace. No native function overrides.
local M={}
local storage=require('envTraffic/config/storage')
local finalFilter=require('envTraffic/presentation/finalFilter')
local active=false
local session=0
local data=nil
local elapsed=0
local simElapsed=0
local rows=0
local dropped=0
local lastPath=nil
local lastError=nil
local LIMIT=18000
local sqrt,acos,atan2,deg=math.sqrt,math.acos,math.atan2,math.deg
local function vector(v)
  return v and {v.x,v.y,v.z} or nil
end
local function quaternion(q)
  return q and {q.x,q.y,q.z,q.w} or nil
end
local function distance(a,b)
  if not a or not b then return nil end
  local x,y,z=a.x-b.x,a.y-b.y,a.z-b.z
  return sqrt(x*x+y*y+z*z)
end
local function angle(a,b)
  if not a or not b then return nil end
  local dot=a.x*b.x+a.y*b.y+a.z*b.z
  local ma=sqrt(a.x*a.x+a.y*a.y+a.z*a.z)
  local mb=sqrt(b.x*b.x+b.y*b.y+b.z*b.z)
  if ma*mb<1e-9 then return nil end
  return deg(acos(math.max(-1,math.min(1,dot/(ma*mb)))))
end
local function basis(p)
  if not p then return nil end
  local f,u=p.forward,p.up
  if not f or not u then return {positionM=vector(p.pos)} end
  local r=p.right
  if not r then
    local x,y,z=f.y*u.z-f.z*u.y,f.z*u.x-f.x*u.z,f.x*u.y-f.y*u.x
    local l=sqrt(x*x+y*y+z*z)
    if l>1e-9 then r={x=x/l,y=y/l,z=z/l} end
  end
  local horizontal=sqrt(f.x*f.x+f.y*f.y)
  return {positionM=vector(p.pos),forward=vector(f),right=vector(r),up=vector(u),
    yawDeg=deg(atan2(f.y,f.x)),pitchDeg=deg(atan2(f.z,horizontal)),
    bankApproxDeg=r and deg(atan2(-r.z,u.z)) or nil,
    velocityMps=p.moveSpeed and {p.moveSpeed.x*50,p.moveSpeed.y*50,p.moveSpeed.z*50} or nil}
end
local function live(v)
  local pos=v:getPosition()
  local f=v:getDirectionVector()
  local u=v:getDirectionVectorUp()
  local rotation=v:getRotation()
  -- The native raw direction and the PM presentation forward use the same
  -- logical basis; both graphics-facing axes are flipped from that basis.
  local forward={x=f.x,y=f.y,z=f.z}
  local p={pos=pos,forward=forward,up=u}
  local result=basis(p)
  result.nativeDirectionVectorRaw=vector(f)
  result.bodyAxisQuaternion=quaternion(quatFromDir(vec3(f.x,f.y,f.z),vec3(u.x,u.y,u.z)))
  result.sceneRotationQuaternion=quaternion(rotation)
  return result
end
function M.active() return active end
function M.begin(entry,carrierId)
  if active then return false,'Carrier capture is already active' end
  if not entry or not carrierId then return false,'Enter a GELua vehicle using its native carrier first' end
  session=session+1
  active=true;elapsed=0;simElapsed=0;rows=0;dropped=0;lastError=nil
  local status=entry.instance.getManagerStatus()
  data={format='EnvTrafficCarrierPoseCaptureV3',build='V1310',session=session,
    startedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ'),geluaId=entry.id,
    geluaKind=entry.kind,model=status.model,carrierId=carrierId,
    units={position='metres',angle='degrees',time='seconds',velocity='m/s',quaternion='x,y,z,w'},
    notes={
      'GE before/after are sampled around setClusterPosRelRot. Native physics may update after both reads; the next frame before pose is authoritative for delayed movement.',
      'Carrier raw forward/up axes are compared with the GELua logical forward/up basis; the graphics-facing axes are reversed on both. getRotation can be stale.',
      'Intended native orientation is quatFromDir(GELua.forward, GELua.up), correcting the prior 180-degree heading inversion. The native correction is inverse(observed)*one-frame-predicted orientation.',
      'GELua physics is getResetPose, presentation is getDestructionVfxTarget. Both position and orientation advance one frame from this same filtered/visual pose to offset native cluster latency; 90 ms smoothing is not a lead.',
      'yaw/pitch/bankApprox are diagnostic angles derived from forward/up; bankApprox is not a canonical world Euler decomposition.',
      'bodyAxisQuaternion is reconstructed from the live native forward/up axes, while sceneRotationQuaternion comes directly from getRotation.',
      'Recording itself never changes physics, presentation, camera, or carrier transforms.',
      'Carrier ID changes during a capture are recorded when the same GELua target resumes under a new selected native carrier.'},
    samples={}}
  return true,session
end
function M.tick(dtReal,dtSim)
  if not active then return end
  elapsed=elapsed+math.max(0,dtReal or 0)
  simElapsed=simElapsed+math.max(0,dtSim or 0)
end
function M.before(entry,v,physicsPose,presentationPose,observedRotation,desiredRotation,presentationRotation,dx,dy,dz,dw,previousPosition,commandX,commandY,commandZ)
  if not active then return nil end
  if not entry or entry.id~=data.geluaId then return nil end
  if v:getID()~=data.carrierId then
    data.carrierId=v:getID()
    data.carrierReplacements=(data.carrierReplacements or 0)+1
  end
  if rows>=LIMIT then dropped=dropped+1;return nil end
  local before=live(v)
  local raw=basis(physicsPose)
  local display=basis(presentationPose)
  local expected={x=presentationPose.pos.x,y=presentationPose.pos.y,z=presentationPose.pos.z}
  local origin={x=before.positionM[1],y=before.positionM[2],z=before.positionM[3]}
  local errX,errY,errZ=origin.x-expected.x,origin.y-expected.y,origin.z-expected.z
  local sample={index=rows+1,tReal=elapsed,tSim=simElapsed,carrierId=v:getID(),
    geluaPhysics=raw,geluaPresentation=display,
    nativeBefore=before,
    commanded={positionM={commandX,commandY,commandZ},absoluteQuaternion=quaternion(desiredRotation),
      presentationQuaternion=quaternion(presentationRotation),
      observedNativeQuaternion=quaternion(observedRotation),
      relativeQuaternion={dx,dy,dz,dw},
      positionLeadM={commandX-expected.x,commandY-expected.y,commandZ-expected.z},
      previousCommandPositionM=vector(previousPosition)},
    errorBefore={positionVsPresentationM={errX,errY,errZ},
      distanceVsPresentationM=sqrt(errX*errX+errY*errY+errZ*errZ),
      distanceVsPhysicsM=physicsPose and distance(origin,physicsPose.pos) or nil,
      presentationVsPhysicsM=physicsPose and distance(expected,physicsPose.pos) or nil,
      forwardAngleVsPresentationDeg=angle({x=before.forward[1],y=before.forward[2],z=before.forward[3]},presentationPose.forward),
      upAngleVsPresentationDeg=angle({x=before.up[1],y=before.up[2],z=before.up[3]},presentationPose.up),
      signedYawDeltaDeg=((before.yawDeg-display.yawDeg+180)%360)-180,
      pitchDeltaDeg=before.pitchDeg-display.pitchDeg,
      bankApproxDeltaDeg=before.bankApproxDeg-display.bankApproxDeg},
    smoothingMs=finalFilter.getMilliseconds()}
  rows=rows+1
  data.samples[rows]=sample
  return sample
end
function M.after(sample,v)
  if sample then sample.nativeImmediatelyAfterCall=live(v) end
end
function M.stop(reason)
  if not active then return false,'No carrier capture is active' end
  active=false
  data.stoppedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ')
  data.elapsedRealSeconds=elapsed;data.elapsedSimulationSeconds=simElapsed
  data.summary={samples=rows,dropped=dropped,reason=reason or 'manual_stop'}
  local path=storage.profile(string.format('envtraffic_carrier_%s_session%03d.json',
    os.date('%Y%m%d_%H%M%S'),session))
  local ok,res=pcall(jsonWriteFile,path,data,true)
  data=nil
  if not ok or res==false then
    lastError=ok and 'jsonWriteFile returned false' or tostring(res)
    return false,lastError
  end
  lastPath=path;lastError=nil
  log('I','EnvTraffic.CarrierCapture','Saved '..path)
  return true,path
end
function M.status()
  return {active=active,rows=rows,dropped=dropped,path=lastPath,error=lastError,
    geluaId=data and data.geluaId or nil,carrierId=data and data.carrierId or nil}
end
return M
