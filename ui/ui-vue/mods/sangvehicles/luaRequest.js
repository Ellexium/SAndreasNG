// The engine callback is an external asynchronous boundary. Never retry mutations.
export function request(command, timeout=8000) {
  return new Promise((resolve,reject)=>{
    const timer=setTimeout(()=>reject(new Error('Lua response timed out')),timeout)
    try { window.bngApi.engineLua(command,data=>{clearTimeout(timer);resolve(data)}) }
    catch(error){clearTimeout(timer);reject(error)}
  })
}
export function call(extension,method,args,timeout) {
  const code=`extensions.${extension} and extensions.${extension}.${method}(${args.map(a=>window.bngApi.serializeToLua(a)).join(',')})`
  return request(code,timeout)
}
