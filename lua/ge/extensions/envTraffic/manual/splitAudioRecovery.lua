-- Audio recovery follows committed native multiseat transitions.
local M={}
local nativeAudio=require('envTraffic/audio/geLuaCarriers')
local running,pending=false,false
local lastEnabled,lastCount
function M.start()
  running,pending=true,false
  lastEnabled,lastCount=nil,nil
end
function M.stop() running,pending=false,false end
function M.participantsChanged()
  if running and (pending or settings.getValue('multiseat')==true or
    (core_multiseat and core_multiseat.isConfigurationEditActive()) or lastEnabled) then pending=true end
end
function M.splitChanged(enabled,count)
  if not running then return end
  if enabled~=lastEnabled or count~=lastCount then pending=true end
  lastEnabled,lastCount=enabled,count
end
function M.advance()
  if not pending then return end
  if core_multiseat and (core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive()) then return end
  pending=false
  local manual=nativeAudio.recoverLostCarriers()
  log('I','EnvTraffic.SplitAudioRecovery',string.format('RECOVERY_END geluaRestored=%d',manual))
end
return M
