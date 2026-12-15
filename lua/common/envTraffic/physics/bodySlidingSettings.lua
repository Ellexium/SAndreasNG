-- The shared COL ground solver owns body sliding resistance for cars, aircraft and boats.
local M={}
local defaults={
  carRoof=0.50999999, carSide=0.379999995, carUnderside=0.00999999978,
  carUndersideSoftGround=0.5, -- GE terrain material contribution; not a VLua tuning field.
  aircraftFactor=0.5, aircraftGearless=0.7, aircraftGearIntact=0.449999988,
  boatFactor=0.55, heliSkidSlide=1, heliSkidYaw=0,
  massExponent=0.35, referenceMassKg=1500,
}
local values={}
for k,v in pairs(defaults) do values[k]=v end
function M.get() return values end
function M.set(key,value)
  if defaults[key]==nil or type(value)~='number' or value~=value then return false end
  if key=='referenceMassKg' then value=math.max(100,math.min(50000,value))
  elseif key=='massExponent' then value=math.max(0,math.min(1,value))
  elseif key=='heliSkidYaw' then value=math.max(0,math.min(12,value))
  elseif key=='heliSkidSlide' then value=math.max(0,math.min(6,value))
  else value=math.max(0,math.min(3,value)) end
  values[key]=value
  return true
end
function M.reset() for k,v in pairs(defaults) do values[k]=v end end
function M.workerLiteral()
  local parts={}
  for _,k in ipairs({'carRoof','carSide','carUnderside','aircraftFactor',
      'aircraftGearless','aircraftGearIntact','boatFactor','heliSkidSlide','heliSkidYaw','massExponent','referenceMassKg'}) do
    parts[#parts+1]=k..'='..string.format('%.8g',values[k])
  end
  return '{'..table.concat(parts,',')..'}'
end
function M.setAll(config)
  for k,v in pairs(config) do M.set(k,v) end
end
return M
