-- Material-aware blur controller, adapted from Hands on the Wheel (HOTW).
-- HOTW copyright (c) 2026 1Matzh. Adapted with permission.
local M={}
local effect,shader,owned,originalBin,appliedStrength
local interval=0.25
local elapsed=interval
local ownershipLost=false
local velocityOnlyBin='EnvTrafficVelocityOnly'
local patchedHotw,originalHotwUpdate

-- MP-04: suspend only HOTW's blur ownership maintenance while any owned carrier is driven.
local function suspendedHotwUpdate() end

local function resumeHotw()
  if not patchedHotw then return end
  if patchedHotw.update==suspendedHotwUpdate then
    patchedHotw.update=originalHotwUpdate
  end
  patchedHotw,originalHotwUpdate=nil,nil
  log('I','EnvTraffic.Monkeypatch','MP-04 HOTW blur update restored')
end

local function suspendHotw()
  if not extensions.isExtensionLoaded('hotw') then resumeHotw();return end
  local hotw=require('hotw/materialMotionBlur')
  if hotw==patchedHotw then return end
  resumeHotw()
  originalHotwUpdate=hotw.update
  patchedHotw=hotw
  hotw.update=suspendedHotwUpdate
  hotw.stop()
  log('I','EnvTraffic.Monkeypatch','MP-04 HOTW blur yielded to driven carrier')
end

local function stockEffect()
  return scenetree.findObject('PostFxMotionBlur')
end

local function release()
  effect:disable()
  local stock=stockEffect()
  if stock==owned and stock:getField('renderBin',0)==velocityOnlyBin then
    stock:disable()
    stock:setField('renderBin',0,originalBin)
    log('I','EnvTraffic.Monkeypatch','RESTORED PostFxMotionBlur.renderBin='..originalBin)
    if settings.getValue('PostFXMotionBlurEnabled') then stock:enable() end
  end
  owned,originalBin=nil,nil
end

local function create()
  shader=assert(createObject('ShaderData'))
  shader.DXComputShaderName='shaders/common/postFx/envTraffic/materialMotionBlur.cs.hlsl'
  shader.pixVersion=5.0
  shader:registerObject('EnvTrafficMotionBlurShader')

  effect=assert(createObject('PostEffect'))
  effect.isEnabled=false
  effect.allowReflectPass=false
  effect:setField('renderTime',0,'PFXBeforeBin')
  effect:setField('renderBin',0,'OverlayRender')
  effect:setField('shader',0,'EnvTrafficMotionBlurShader')
  effect:setField('stateBlock',0,'PFX_DefaultStateBlock')
  effect:setField('texture',0,'$backBuffer')
  effect:setField('texture',1,'#VelocityBuffer')
  effect:setField('texture',2,'#prepass[RT0]')
  effect:setField('texture',3,'#prepass[Depth]')
  effect:setField('target',0,'$backBuffer')
  effect:registerObject('EnvTrafficMotionBlur')
end

local function anyDrivenCarrier(carriers)
  for _,c in carriers.each() do
    local host=c.binding()
    if host and c.getDrivingTarget(host) then return true end
  end
  return false
end

local function refresh(carriers)
  local stock=stockEffect()
  local driven=anyDrivenCarrier(carriers)
  local adapter=Engine.Render.getAdapterType()
  local available=stock and (driven or be:getPlayerVehicle(0))
    and (adapter=='Direct3D12' or adapter=='Vulkan')
    and settings.getValue('GraphicLightingQuality')~='Lowest'
    and settings.getValue('PostFXMotionBlurEnabled')
  local strength=available and (tonumber(settings.getValue('PostFXMotionBlurStrength')) or 1)
  if not available or strength<=0 then
    if owned then release() end
    resumeHotw()
    return
  end
  if driven then
    suspendHotw()
  else
    resumeHotw()
  end
  local hotw=scenetree.findObject('HotwMaterialMotionBlur')
  if hotw and hotw:isEnabled() then
    if owned then release() end
    resumeHotw()
    return
  end
  if owned and owned~=stock then release() end
  local bin=stock:getField('renderBin',0)
  if owned and bin~=velocityOnlyBin then
    release()
    ownershipLost=true
    resumeHotw()
    log('W','EnvTraffic.Monkeypatch','MP-02 OWNERSHIP_LOST: native render bin changed; material blur suspended')
    return
  end
  -- Do not capture a foreign velocity-only bin as the native schedule.
  if bin=='HotwVelocityOnly' or (not owned and bin==velocityOnlyBin) then
    if owned then release() end
    resumeHotw()
    return
  end
  if not effect then create() end
  if strength~=appliedStrength then
    effect:setShaderConst('$blurStrength',strength)
    appliedStrength=strength
  end
  if not owned then
    owned,originalBin=stock,bin
  end
  if bin~=velocityOnlyBin then
    stock:disable()
    -- MONKEYPATCH: preserve stock velocity data, replace its color blur with
    -- a material-aware pass so procedural vehicle pixels are not smeared.
    stock:setField('renderBin',0,velocityOnlyBin)
    log('I','EnvTraffic.Monkeypatch','ACQUIRED PostFxMotionBlur.renderBin '..bin..' -> '..velocityOnlyBin)
  end
  if not stock:isEnabled() then stock:enable() end
  if not effect:isEnabled() then effect:enable() end
end

function M.update(dt,requested,carriers)
  if not requested then
    if owned then release() end
    resumeHotw()
    elapsed=interval
    ownershipLost=false
    return
  end
  if ownershipLost then return end
  elapsed=elapsed+dt
  if elapsed<interval then return end
  elapsed=0
  refresh(carriers)
end

-- HOTW calls this synchronously before saving the native render bin.
function M.onMaterialMotionBlurAcquire(provider)
  if provider=='hotw' and owned then release() end
end

function M.clear()
  if owned then release() end
  resumeHotw()
  if effect then effect:delete();effect=nil end
  if shader then shader:delete();shader=nil end
  appliedStrength=nil
  ownershipLost=false
  elapsed=interval
end

return M
