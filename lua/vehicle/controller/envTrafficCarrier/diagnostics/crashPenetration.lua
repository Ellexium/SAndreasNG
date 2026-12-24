-- V305 worker-side, opt-in read-only Atlas/EnvTraffic overlap telemetry.
local M={}
-- V305 opt-in penetration forensic recorder. No physics authority, no state correction.
local depthTraceEnabled=false
local depthTraceSession=0
local depthTracePlayerId=0
local depthTraceSequence=0
local depthTraceScratch={} -- independent of the live solver's manifold
local depthTraceRows={}
function M.enable(flag,session,player)
  depthTraceEnabled=(flag==1 or flag==true)
  depthTraceSession=math.floor(tonumber(session) or 0)
  depthTracePlayerId=math.floor(tonumber(player) or 0)
  depthTraceSequence=0
  depthTraceRows={}
  return true
end
function M.activeFor(id) return depthTraceEnabled and tonumber(id)==depthTracePlayerId end
function M.begin(id)
  if not M.activeFor(id) then return end
  for i=1,#depthTraceRows do depthTraceRows[i]=nil end
end
function M.sample(m,j,solverCount,predicted,atlasBoxManifold,colPhysics,probeOnly,detailedSurface)
  if not M.activeFor(m.id) then return end
  local shape=j.car.collision
  if not shape or not m.shape then return end
  -- Actual Atlas JBeam-derived boxes, NOT speculative/expanded shell geometry.
  -- Do not change atlasBoxManifold or the solver response, and do not pretend
  -- this sphere-vs-box surrogate is native node/triangle mesh penetration.
  local realCount=colPhysics.atlasBoxContacts(shape,m.shape,depthTraceScratch,
    -(m.leadX or 0),-(m.leadY or 0),-(m.leadZ or 0),nil,detailedSurface and colPhysics.atlasSurfaceWorld(shape,j.state) or nil)
  local maxReal,sumReal=0,0
  local realRows={}
  for k=1,realCount do
    local c=depthTraceScratch[k]
    local d=c[4] or 0
    if d>maxReal then maxReal=d end
    sumReal=sumReal+d
    realRows[#realRows+1]=string.format('{%.9g,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g}',
      d,c[10] or 0,c[5],c[6],c[7],c[1],c[2],c[3])
  end
  local maxSolver,sumSolver=0,0
  local solverRows={}
  for k=1,solverCount do
    local c=atlasBoxManifold[k]
    local d=c[4] or 0
    if d>maxSolver then maxSolver=d end
    sumSolver=sumSolver+d
    solverRows[#solverRows+1]=string.format('{%.9g,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g}',
      d,c[10] or 0,c[5],c[6],c[7],c[1],c[2],c[3])
  end
  -- V307: sample both ghost shapes independently even if the active solver
  -- uses the real JBeam boxes. No ghost diagnostics can alter the manifold.
  local ghostMax,extensionMax=0,0
  if m.ghostMode then
    if m.ghostShell then
      local count=colPhysics.contacts(shape,m.ghostShell,depthTraceScratch)
      for k=1,count do ghostMax=math.max(ghostMax,depthTraceScratch[k][4] or 0) end
    end
    -- Extended ghost geometry no longer exists. Shifted Atlas solver depth
    -- is reported separately and is never mislabeled ghost penetration.
  end
  -- Only send penetrating pairs; one empty packet per sampling tick captures
  -- release/separation without generating per-car snapshots for the full fleet.
  if realCount==0 and solverCount==0 and ghostMax==0 and extensionMax==0 then return end
  if #depthTraceRows>=32 then return end
  depthTraceRows[#depthTraceRows+1]=string.format(
    '{%d,%.9g,%.9g,%d,%.9g,%.9g,%d,%d,%d,%d,%.9g,%.9g,%.9g,{%s},{%s},%d,%.9g,%.9g}',
    j.car.id,maxReal,sumReal,realCount,maxSolver,sumSolver,solverCount,
    predicted and 1 or 0,m.ghostMode and 1 or 0,
    (j.car.id==-100000 or j.manualControlled) and 1 or 0,
    j.state.pos.x,j.state.pos.y,j.state.pos.z,
    table.concat(realRows,','),table.concat(solverRows,','),
    probeOnly and 1 or 0,ghostMax,extensionMax)
end
function M.flush(m,vehicleId,lifetime,obj)
  if not M.activeFor(m.id) then return end
  if not obj or not obj.queueGameEngineLua then return end
  depthTraceSequence=depthTraceSequence+1
  obj:queueGameEngineLua(string.format(
    'if envTraffic and envTraffic._crashSnapshotWorkerDepth then envTraffic._crashSnapshotWorkerDepth(%d,%d,%d,%d,%d,%.9g,{%s}) end',
    vehicleId,depthTraceSession,m.id,m.serial,depthTraceSequence,lifetime,
    table.concat(depthTraceRows,',')))
  for i=1,#depthTraceRows do depthTraceRows[i]=nil end
end


return M
