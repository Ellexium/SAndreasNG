-- Shared, append-only forensic wire format. Optional scalar fields use false;
-- boolean fields retain their actual values. No decoding in the live pipeline.
local M={version=1}
M.fields={
  start={'kind','workerClock'},
  frame={'kind','tick','elapsedSim','workerClock','vehicles'},
  vehicle={'id','epoch','route','simTime','ticks','droppedTicks','x','y','z','fx','fy','fz','ux','uy','uz','vx','vy','vz','wx','wy','wz','rawSteer','effectiveSteer','drive','brake','steer','handbrake','allowedMps','limiter','decisionCode','blocker','predictionBlocker','junctionBlocker','pathIndex','routeMeters','routeEdge','needsRoute','routeEnd','parkedStatus','disabled','paused','sleeping','manual','simplePathOnly','physicalEligible','groundPending','groundMode','rateHz','gear','recoveryDirection','recoverySpeed','recoveryReason','queueLeader','noMotionSeconds','ground','wheelContacts','surfaceAdhesion','gasPedal','bodyGroundContacts','sleepResidence','playerInteracted'},
  ground={'valid','x','y','z','nx','ny','nz','geSampleAgeWorkerSeconds'},
  wheelContact={'hit','compression'},
  route={'kind','revision','id','epoch','cruiseMps','routeIsRoad','dimensions','profile','wheels','waypoints','prepared'},
  dimensions={'frontExtent','rearExtent','halfWidth','halfHeight'},
  profile={'wheelbase','pivot','lockRadians','minRadius','steerSpeedSq','lateralAccel','brake','accel','entryLead','exitTail'},
  waypoint={'x','y','z','roadX','roadY','roadZ','radius','workerNodeIndex','lane','laneCount','junction','speedLimit','drivability','opposingSide'},
  prepared={'x','y','z','navIndex','corner','arcMeters','length','tx','ty','bodyTx','bodyTy','curvature','nominalSteer','speedSq','localSpeedSq'},
  decision={'kind','tick','id','epoch','simTime','dt','route','inputPose','direction','target','preparedSpeed','desiredSpeed','rawAllowed','normalSteer','normalReason','normalBlocker','finalAllowed','finalLimiter','finalBlocker','drive','brake','steer','handbrake','pathIndex','routeMeters','headingError','followCap','otherCap','junctionCap','signalCap','predictionReused','predictionThreat','followId','followGap','followLead','junctionState','junctionMarker','junctionDistance','junctionOwnETA','junctionFoeETA','junctionThreat','junctionCommitted','signal','queueLeader','routeEnd','rerouteRequested','rerouteReason','rerouteBlocker','rerouteOutcome','rerouteOutcomeReason','rerouteAckSeq','recovery','predictionTests','junctionTests','recoveryPlan','recoveryAdmission','junctionWaitSince','junctionClaimSince'},
  inputPose={'x','y','z','fx','fy','fz','ux','uy','uz','vx','vy','vz','rawSteer','effectiveSteer'},
  neighbor={'id','x','y','z','fx','fy','fz','vx','vy','vz','frontExtent','rearExtent','halfWidth','halfHeight','parkedStatus','disabled','manual','playerProxy'},
  predictionTest={'neighbor','branch','cap','followingGap','leadMps','timeToConflict','stationaryCap'},
  junctionTest={'neighbor','otherMarker','myDistance','otherDistance','conflictX','conflictY','occupies','unable','ownETA','foeETA','movingCommit','outcome'},
  recovery={'active','wait','activeTime','direction','signedTargetMps','steer','distance','clearance','blocker','reason','worldProbe','failedSeconds','netStall','lastFailure'},
  recoveryPlan={'routeFx','routeFy','laneX','laneY','normalSteer','blocker','laneBlocked','preferredMargin','contactEligible','priorDirection','priorSteer','priorSide','neighbors','contactPlanes','candidates','selectedKey','selectedDirection','outcome','crossing','startRoadExcess'},
  recoveryNeighbor={'id','centerX','centerY','fx','fy','vx','vy','halfLength','halfWidth','initialSeparation','protected'},
  contactPlane={'lx','ly','lz','nx','ny','nz','plane'},
  candidate={'phase','key','steer','direction','normal','contact','outcome','score','distance','clearance','probeX','probeY','probeFx','probeFy','side','opening','lateral','laneDrift','stopReason','stopId','stopStep','stopGap','worldResult','worldSource','worldProbes','along','heading','overshoot','finalX','finalY','finalFx','finalFy','roadDrift','roadPeak'},
  worldProbe={'kind','x','y','z','dx','dy','dz','length','result'},
  contact={'kind','tick','idA','epochA','idB','epochB','simA','simB','authoredCOL','predicted','ambientA','ambientB','points','beforeA','beforeB','afterA','afterB'},
  contactPoint={'normalX','normalY','normalZ','depth','x','y','z'},
  renderFrame={'elapsedReal','dtReal','dtSim','camera','vehicles'},
  camera={'x','y','z','fx','fy','fz','ux','uy','uz','tanV','tanH'},
  renderedVehicle={'id','epoch','model','x','y','z','fx','fy','fz','ux','uy','uz','parkedStatus','disabled','paused','dormant','manual','health','status','routeError','routeFailures','awaitingPose','hasRenderPose','bodyPublished','presentedAt','geRouteRevision','playerInteracted','positionSource'},
  geRoute={'revision','id','epoch','waypoints'},
  geWaypoint={'node','x','y','z','roadX','roadY','roadZ','radius','lane','laneCount','junction','oneWay','laneOffset','speedLimit','drivability','opposingSide'},
  graphNode={'id','x','y','z','radius'},
  graphLink={'from','to','oneWay','inNode','lanes','speedLimit','drivability'},
}
local function append(out,v)
  local t=type(v)
  if t=='number' then
    out[#out+1]=(v==v and v~=math.huge and v~=-math.huge) and string.format('%.17g',v) or 'false'
  elseif t=='string' then out[#out+1]=string.format('%q',v)
  elseif t=='boolean' then out[#out+1]=v and 'true' or 'false'
  elseif t=='table' then
    out[#out+1]='{'
    for i=1,#v do append(out,v[i]);out[#out+1]=',' end
    out[#out+1]='}'
  else out[#out+1]='false' end
end
function M.encode(row)
  local out={};append(out,row);return table.concat(out)
end
return M
