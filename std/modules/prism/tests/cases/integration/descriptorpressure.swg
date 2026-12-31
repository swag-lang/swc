#global #[Swag.StrictSafety]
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

// The whole set of eager material bindings must fit while the active scene
// still owns its descriptors. A rejected upload leaves room for a smaller one.
#[Swag.TestTag("integration.renderer.vulkan.materialdescriptorpressure")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    let original = screenCube()
    expect renderer.upload(ref original)
    let vertices = renderer.primitives[0].vertices

    let texture = expect gpu.createTexture({width: 1, height: 1, mipmaps: false}, [255_u8, 255, 255, 255])
    defer gpu.destroyTexture(texture)
    let sampler = expect gpu.createSampler({})
    defer gpu.destroySampler(sampler)
    const Images   = cast(u32, Gpu.DescriptorKind.Texture)
    const Samplers = cast(u32, Gpu.DescriptorKind.Sampler)
    let initial    = device.descriptorStats()
    Swag.require(initial.tables[Images].free >= 2 and initial.tables[Samplers].free >= 2)
    var held: Array!{Descriptor}
    defer
    {
        for entry in held
        {
            gpu.destroyDescriptor(entry)
        }
    }

    for _ in initial.tables[Images].free - 1
    {
        held.add(expect gpu.createTextureDescriptor(texture))
    }

    for _ in initial.tables[Samplers].free - 1
    {
        held.add(expect gpu.createSamplerDescriptor(sampler))
    }

    let before = device.descriptorStats()
    let allocations = Gpu.Diagnostics.allocationCount(device)
    for kind in [Gpu.DescriptorKind.Sampler, Gpu.DescriptorKind.Texture]
    {
        var replacement = texturedSquare({magFilter: .Nearest})
        replacement.images.add(Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 255, 255]))
        if kind == .Sampler
        {
            replacement.samplers.add({magFilter: .Linear})
        }
        else
        {
            // The one source needs both a color and a linear image binding.
            replacement.materials[0].unlit = false
            replacement.materials[0].setTexture(.Normal, {texture: 0})
        }

        var denied = false
        catch renderer.upload(ref replacement) as failure
        {
            if failure is Gpu.DescriptorCapacityError as pressure
            {
                denied = pressure.kind == kind and pressure.requested == 2 and pressure.available == 1 and not pressure.retiring
            }
        }

        let after = device.descriptorStats()
        Swag.require(renderer.primitives[0].vertices == vertices, "the rejected upload replaced active geometry")
        for name in [Gpu.DescriptorKind.Texture, .Sampler]
        {
            let table = cast(u32, name)
            Swag.require(after.tables[table].free == 1 and after.tables[table].live == before.tables[table].live and
                         after.tables[table].retiring == before.tables[table].retiring and
                         after.tables[table].peakOccupied == before.tables[table].peakOccupied,
                         Format.toString("a rejected scene used the last % descriptor", name))
        }

        Swag.require(denied and Gpu.Diagnostics.allocationCount(device) == allocations)
    }

    var accepted = texturedSquare({magFilter: .Nearest})
    accepted.images.add(Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 255, 255]))
    expect renderer.upload(ref accepted)
    let final = device.descriptorStats()
    Swag.require(renderer.colorEntries[0].isValid() and renderer.samplerEntries[0].isValid())
    Swag.require(final.tables[Images].free == 0 and final.tables[Samplers].free == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
