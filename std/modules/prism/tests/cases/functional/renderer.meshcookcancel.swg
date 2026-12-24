#global private

using Core

enum MeshCookOwner
{
    Replaced
    Released
    Shared
}

// Hold a real cold cook at decode entry. Replacing the scene and releasing its only cell
// must both skip the pack and delivery. A second ticket keeps the same cook alive.
#test
{
    if Swag.jit()
    {
        return
    }

    var files  = documentFiles()
    let path   = writeSpheresDocument(ref files, 1, 4)
    var scene  = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let file   = ref scene.meshes[0].primitives[0].deferred
    let recipe = MeshCook.recipe(file, true)

    for owner in [MeshCookOwner.Replaced, .Released, .Shared]
    {
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        let tiers: [1] Cook.Tier = [{path: directory}]
        var cache: Cook.Cache
        cache.open({tiers: tiers, racyWindow: 0})
        let store     = ref cache
        let key       = expect cache.keyOf(recipe)
        let cook      = MeshCook{enabled: true, paged: true, key: key}
        let streaming = MeshStreaming.create(store, true)
        var requests: Array!{Streaming.Request}
        for range in file.ranges
        {
            requests.add(streaming.loader.request({source: streaming.source, resource: range.path.toString(), offset: range.offset, size: range.size}))
        }

        var entered  = Sync.Event.create()
        var resume   = Sync.Event.create()
        var finished = Sync.Event.create()
        let started  = ref entered
        let proceed  = ref resume
        let complete = ref finished
        defer
        {
            resume.signal()
            MeshStreaming.close(streaming)
        }

        var outcome: {cancelled: bool, bytes: u64}
        let result  = ref outcome
        let job     = ref cook
        let request = streaming.loader.request({key: 1, after: requests.toSlice(), decode: func|file, job, store, started, proceed, complete, result, owner|(context: *Streaming.DecodeContext) fail
        {
            defer complete.signal()
            started.signal()
            if owner == .Replaced
            {
                var timer: Time.Stopwatch
                timer.start()
                while not context.isCancelled() and timer.elapsedMilliseconds() < 2000
                {
                    Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
                }
            }
            else
            {
                discard try proceed.waitFor(Time.Duration.fromMilliseconds(5000))
            }

            result.cancelled = context.isCancelled()
            discard try decodeCookedMesh(context, file, deref job, store)
            result.bytes = context.output.count
        }})

        for dependency in requests
        {
            streaming.loader.release(dependency)
        }

        let enteredDecode = expect entered.waitFor(Time.Duration.fromMilliseconds(5000))
        var shared: Streaming.Request
        if owner == .Replaced
        {
            streaming.clear()
        }
        else
        {
            if owner == .Shared
            {
                shared = streaming.loader.request({key: 1})
            }

            streaming.loader.release(request)
            resume.signal()
        }

        let ended = expect finished.waitFor(Time.Duration.fromMilliseconds(5000))
        Swag.require(enteredDecode and ended)
        Swag.check(outcome.cancelled == (owner != .Shared))
        Swag.check((outcome.bytes != 0) == (owner == .Shared))
        cache.waitPublications()
        Swag.check(cache.lookup(MeshCook.cooker(), key).isHit() == (owner == .Shared))
        if owner == .Shared
        {
            streaming.loader.waitFor(shared)
            Swag.check(streaming.loader.state(shared) == .Ready)
        }
    }
}
