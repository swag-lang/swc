#global private

using Core

struct MeshReadSource
{
    memory:    Streaming.MemorySource
    offset:    u64
    remaining: u32
    attempts:  u32
}

impl Streaming.ISource for MeshReadSource
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        let memory: Streaming.ISource = ref .memory
        for read in reads
        {
            let single: [1] *Streaming.Read = [read]
            if read.offset == .offset
            {
                .attempts += 1
                if .remaining
                {
                    .remaining -= 1
                    read.setFailed("mesh range read interrupted")
                    completions.push(single)
                    continue
                }
            }

            memory.submit(single, completions)
        }
    }
}

// A retained failed range must not poison the next attempt. An ongoing source failure
// settles after the same two attempts and leaves its cause in the viewer.
#test
{
    var files     = documentFiles()
    let path      = writeSpheresDocument(ref files, 1, 0)
    let scene     = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let primitive = ref scene.meshes[0].primitives[0].deferred
    let range     = ref primitive.ranges[0]
    let contents  = expect File.readAllBytes(range.path)
    for failures, scenario in [1_u32, 3, 1, 3]
    {
        var source = MeshReadSource{offset: range.offset, remaining: failures}
        source.memory.add(WorldPack.Resource, contents.toSlice())
        var hud:      DebugDraw.Hud
        var activity: ViewActivityLog
        activity.hud = ref hud
        let cooking   = scenario >= 2
        var cache: Cook.Cache
        let streaming = MeshStreaming.create(ref cache, cooking)
        defer MeshStreaming.close(streaming)
        streaming.activity = ref activity
        let file = Memory.new!{PrimitiveFile}()
        deref file = deref primitive
        streaming.meshes.add({file: file, backing: ref source, profileName: "Sphere"})

        let retained = streaming.loader.request({source: ref source, resource: WorldPack.Resource, offset: range.offset,
                                                 size: range.size, key: range.key()})
        defer streaming.loader.release(retained)
        streaming.loader.waitFor(retained)
        Swag.require(streaming.loader.state(retained) == .Failed)
        streaming.start(1, active: not cooking)
        if cooking
        {
            streaming.active.add(0)
            streaming.loadWhole(0, cooking: true)
        }

        let mesh = ref streaming.meshes[0]
        for _ in 4
        {
            if mesh.request.isValid()
            {
                streaming.loader.waitFor(mesh.request)
            }

            streaming.delivered.clear()
            streaming.loader.pump(ref streaming.delivered)
            for request in streaming.delivered
            {
                streaming.deliver(request)
            }

            streaming.followDemand()
        }

        Swag.check(source.attempts == 2)
        let count = ref activity.cooks[cast(u32, ViewCook.Meshes)]
        Swag.check(count.queued == 0 and count.cooking == 0)
        let warnings = ref hud.warnings
        if failures == 1
        {
            Swag.require(streaming.ready.count == 1 and mesh.stage == .Whole)
            var bytes = streaming.loader.data(streaming.ready[0].request)
            if cooking
            {
                let cooked = expect cookedLevelsOf(bytes)
                Swag.require(cooked.parts.count == 1 and count.cooked == 1 and count.failed == 0)
                bytes = cooked.parts[0]
            }

            let geometry = expect geometryOf(bytes)
            Swag.check(geometry.view.indices.count == primitive.indexCount)
            Swag.check(warnings.isEmpty())
        }
        else
        {
            Swag.check(mesh.stage == .Failed and streaming.ready.isEmpty())
            Swag.check(count.failed == (cooking ? 1 : 0))
            Swag.require(warnings.count == 1)
            Swag.check(warnings[0].severity == .Warning and activity.failures.count == 1)
            Swag.check(activity.failures[0] == "Sphere: mesh range read interrupted")
        }
    }
}
