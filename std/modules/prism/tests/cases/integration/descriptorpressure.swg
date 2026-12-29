#global private

using Core

// A two-slot graph allocation with just one descriptor left must leave the table
// untouched so a smaller graph can use the remaining entry.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let buffer = expect gpu.createBuffer({size: 16, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    let table = cast(u32, Gpu.DescriptorKind.Buffer)
    let initial = device.descriptorStats().tables[table]
    Swag.require(initial.free >= 2)
    var held: Array!{Descriptor}
    held.reserve(initial.free - 1)
    defer
    {
        for entry in held
        {
            gpu.destroyDescriptor(entry)
        }
    }

    for _ in initial.free - 1
    {
        held.add(expect gpu.createBufferDescriptor(buffer, 0, 0))
    }

    let before = device.descriptorStats().tables[table]
    Swag.require(before.free == 1)
    var records: GraphRecordBuffer
    defer records.release(gpu)
    var denied = false
    catch records.create(gpu, 2) as failure
    {
        if failure is Gpu.DescriptorCapacityError as pressure
        {
            denied = pressure.kind == .Buffer and pressure.requested == 2 and pressure.available == 1 and not pressure.retiring
        }
    }

    let after = device.descriptorStats().tables[table]
    Swag.require(denied and records.entries.isEmpty() and not records.buffer.isValid())
    Swag.require(after.live == before.live and after.retiring == before.retiring and after.free == before.free and
                 after.peakOccupied == before.peakOccupied,
                 Format.toString("a rejected graph used buffer descriptors: peak % to %", before.peakOccupied, after.peakOccupied))
    Console.printf("rejected graph left % free descriptor and peak at %\n", after.free, after.peakOccupied)
    expect records.create(gpu, 1)
    Swag.require(records.entries.count == 1 and not device.descriptorStats().tables[table].free)
}
