#global private

using Core

// CPU renderers also use dedicated workers: the caller waiting for a mesh
// must never steal and execute its cook from the general scheduler.
#test
{
    if Swag.jit()
    {
        return
    }

    let streams = MeshStreaming.create(null, true)
    defer MeshStreaming.close(streams)
    let caller = Env.Process.currentThreadId()
    var worker: u64
    let request = streams.loader.request({decode: func|ref worker|(_: *Streaming.DecodeContext)
    {
        worker = Env.Process.currentThreadId()
    }})
    streams.loader.waitFor(request)
    Swag.require(worker != 0 and worker != caller)
    streams.loader.release(request)
}
