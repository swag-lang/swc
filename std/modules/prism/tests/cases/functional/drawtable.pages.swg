#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Grow a draw table by one record past a single storage descriptor while keeping
// its original slot numbers and records.
#test
{
    var device: RecordingDevice
    const Slots = 16_u32
    device.featureSet.maxStorageBufferBytes = Slots * #sizeof(Shading.DrawConstants)
    let gpu: IDevice = ref device
    var table: DrawTable
    defer table.release(gpu)
    var scene = screenCube()
    scene.nodes.clear()
    scene.roots.clear()
    var world: RenderWorld
    world.extract(ref scene)
    var boundary = InstanceHandle{}
    for slot in Slots
    {
        boundary = world.add(0, Matrix4x4.createTranslation({cast(f32, slot), 0, 0}))
    }

    expect table.upload(gpu, ref world)
    let oldBuffer  = table.buffer.buffer
    let oldBinding = table.binding()
    let oldLive    = device.liveCount()
    let oldEntries = device.liveEntries(.Buffer)
    let added      = world.add(0, Matrix4x4.createTranslation({17, 0, 0}))
    device.bufferQuota        = 1
    device.bufferBudgetDenial = true
    var denied = false
    catch table.upload(gpu, ref world) as error
    {
        denied = error is GpuMemoryBudgetError
    }

    Swag.require(denied and table.buffer.buffer == oldBuffer and table.binding() == oldBinding)
    Swag.require(device.liveCount() == oldLive and device.liveEntries(.Buffer) == oldEntries)
    device.bufferQuota = Swag.U32.Max
    expect table.upload(gpu, ref world)
    Swag.require(added.slot == Slots and table.records.count == Slots + 1)
    Swag.require(table.drawPages.entries.count == 2 and table.binding() & Shading.PagedDrawRecords != 0)
    Swag.require(matrixOf(table.records[added.slot].model).transformPoint({}) == Vector3{17, 0, 0})
    let page = table.drawPages.entries[1]
    Swag.require(device.tables[cast(u32, page.kind)][page.index].offset == Slots * #sizeof(Shading.DrawConstants))

    let buffer  = table.buffer.buffer
    let binding = table.binding()
    device.bufferWrites.clear()
    world.setTransform(boundary, Matrix4x4.createTranslation({15, 2, 0}))
    world.setTransform(added, Matrix4x4.createTranslation({17, 4, 0}))
    expect table.upload(gpu, ref world)
    Swag.require(table.buffer.buffer == buffer and table.binding() == binding)
    Swag.require(device.bufferWrites.count == 1)
    let update = device.bufferWrites[0]
    Swag.require(update.buffer == buffer.id and update.offset == (Slots - 1) * #sizeof(Shading.DrawConstants))
    Swag.require(update.size == 2 * #sizeof(Shading.DrawConstants))

    world.remove(added)
    expect table.upload(gpu, ref world)
    Swag.require(table.buffer.buffer == buffer and table.binding() & Shading.PagedDrawRecords == 0)
    discard world.add(0, Matrix4x4.createTranslation({17, 0, 0}))
    expect table.upload(gpu, ref world)
    Swag.require(table.buffer.buffer == buffer and table.binding() == binding)
}
