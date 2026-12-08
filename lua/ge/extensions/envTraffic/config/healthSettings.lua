-- One persisted tuning owner for all EnvTraffic health damage events.
local M={}
local storage=require('envTraffic/config/storage')
local file='health.json'
local specs={
  enabled={1,0,1},maximum={100,10,1000},disableAt={15,0,100},
  explosionEnabled={1,0,1},explosionDamage={80,0,300},explosionFalloff={1,0.1,4},
  explosionCar={1,0,4},explosionHelicopter={1,0,4},
  explosionPlane={1,0,4},explosionBoat={1,0,4},explosionHovercraft={1,0,4},
  explosionTraffic={1,0,4},
  tankGunMultiplier={0.05,0,1},tankExplosionMultiplier={0.2,0,1},
  tankCollisionMultiplier={0.35,0,1},
  collisionEnabled={1,0,1},collisionMinSpeed={5.5,0,25},
  collisionReferenceSpeed={16.7,5,60},collisionReferenceDamage={20,0,100},
  collisionMaxDamage={80,0,300},collisionCooldown={0.45,0,3},
  collisionCar={0.389999986,0,4},collisionHelicopter={1.35,0,4},
  collisionPlane={1.6,0,4},collisionBoat={0.8,0,4},
  collisionHovercraft={1,0,4},collisionTraffic={0.699999988,0,4},
  aircraftCrashEnabled={1,0,1},aircraftCrashMinSpeed={22,0,100},
  aircraftCrashMinSpeedLoss={14,0,100},
  aircraftSmokeEnabled={1,0,1},aircraftSmokeBelowHp={30,0,100},
  carSmokeEnabled={1,0,1},carSmokeBelowHp={55,0,100},
  aircraftRotorDetachExplosion={1,0,1},aircraftRotorDetachImpact={1,0,1},
  aircraftRotorDetachHitSpeed={35,0,150},
  aircraftHeliRpmLoss={25,0,100},aircraftHeliThrustLoss={30,0,100},
  aircraftPlaneRpmLoss={25,0,100},aircraftPlaneThrustLoss={30,0,100},
  fuelEnabled={1,0,1},fuelStartingPercent={100,0,100},
  fuelCarCapacity={55,1,2000},fuelCarIdle={1,0,200},fuelCarMax={25,0,2000},
  fuelTankCapacity={600,1,5000},fuelTankIdle={18,0,200},fuelTankMax={260,0,2000},
  fuelHelicopterCapacity={300,1,5000},fuelHelicopterIdle={45,0,500},fuelHelicopterMax={180,0,2000},
  fuelPlaneCapacity={800,1,10000},fuelPlaneIdle={55,0,1000},fuelPlaneMax={400,0,4000},
  fuelBoatCapacity={150,1,5000},fuelBoatIdle={5,0,200},fuelBoatMax={100,0,2000},
  fuelHovercraftCapacity={200,1,5000},fuelHovercraftIdle={8,0,200},fuelHovercraftMax={100,0,2000},
  gunEnabled={1,0,1},gunDamage={1.42999995,0,100},
  gunPanelEnabled={1,0,1},gunPanelHits={6,1,60},gunPanelRadius={0.55,0.05,3},
  gunAircraftEnabled={1,0,1},gunAircraftHits={12,1,100},gunAircraftRadius={0.8,0.05,5},
}
local values,loaded,dirty,clock,saveAt,saveError={},false,false,0,0,nil
function M.load()
  if loaded then return values end
  loaded=true
  local saved=storage.readSetting(file)
  for k,spec in pairs(specs) do
    local v=saved and saved[k]
    values[k]=type(v)=='number' and v==v and math.max(spec[2],math.min(spec[3],v)) or spec[1]
  end
  return values
end
function M.get() return M.load() end
function M.set(k,v)
  local spec=specs[k]
  if not spec or type(v)~='number' or v~=v then return false end
  local nextValue=math.max(spec[2],math.min(spec[3],v))
  if M.load()[k]~=nextValue then
    values[k]=nextValue;dirty=true;saveAt=clock+0.4
  end
  return true
end
function M.snapshot()
  local out={}
  for k,v in pairs(M.load()) do out[k]=v end
  out.savePending=dirty;out.saveError=saveError
  return out
end
function M.flush()
  if not dirty then return true end
  local ok,err=storage.writeSetting(file,values)
  if ok then dirty=false;saveError=nil else saveError=err end
  return ok
end
function M.tick(dt)
  clock=clock+math.min(0.2,math.max(0,dt or 0))
  if dirty and clock>=saveAt then M.flush() end
end
function M.resetDefaults()
  M.load()
  for k,spec in pairs(specs) do values[k]=spec[1] end
  dirty=true
  return M.flush()
end
return M
