local TAG = "EnvTrafficBootstrap"

setExtensionUnloadMode("envTraffic", "manual")
extensions.load("envTraffic")

setExtensionUnloadMode("envTrafficUI", "manual")
-- Refresh only the UI module if the bootstrap runs again after a mod update.
-- Do not unload EnvTraffic physics, worker vehicles or Atlas here.
if extensions.envTrafficUI and type(extensions.unload)=="function" then
  extensions.unload("envTrafficUI")
end
extensions.load("envTrafficUI")
log("I", TAG, "EnvTraffic V1306 UI bootstrap complete")
