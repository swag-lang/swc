#global private

using Core

// A sparse capture follows the active count. A catalog change during a partial capture
// restarts it, and equal priorities still rank by stable primitive index.
#test
{
    var scheduler: StreamingScheduler
    scheduler.executor.start()
    defer scheduler.executor.close()
    let streaming = MeshStreaming.create(null, false, ref scheduler)
    defer Memory.delete(streaming)
    let planner = unwrap streaming.planner
    streaming.meshes.resize(1024)

    func activate(streaming: *MeshStreaming, index: u32)
    {
        let mesh = ref streaming.meshes[index]
        mesh.stage    = .Levels
        mesh.proxy    = 1
        mesh.resident = 1
        mesh.seen     = true
        mesh.scale    = 4
        mesh.coverage = 0.25
        mesh.levels.add(StreamedMeshLevel{bytes: 8})
        mesh.levels.add(StreamedMeshLevel{bytes: 8, error: 1})
        streaming.active.add(index)
    }

    for index in 960_u32 until 1024
    {
        activate(streaming, index)
    }

    planner.capture(streaming, 8 * 65, {})
    Swag.require(planner.running)
    planner.work.wait()
    Swag.require(planner.entries.count == 64 and planner.entries[0].index == 960)
    planner.clearPlan()

    for index in 1_u32 until 258
    {
        activate(streaming, index)
    }

    planner.capture(streaming, 8 * 322, {})
    Swag.require(not planner.running and planner.input == 256)
    streaming.active.remove(960)
    activate(streaming, 0)
    planner.capture(streaming, 8 * 322, {})
    Swag.require(not planner.running and planner.input == 256)
    planner.capture(streaming, 8 * 322, {})
    Swag.require(planner.running)
    planner.work.wait()

    Swag.require(planner.entries.count == streaming.active.items.count)
    Swag.require(planner.entries[0].index == 0 and planner.entries[0].target == 0)
    var previous = 0_u32
    for entry, index in planner.entries where index > 0
    {
        Swag.require(entry.index > previous and entry.index != 960 and entry.target == 1)
        previous = entry.index
    }
}
