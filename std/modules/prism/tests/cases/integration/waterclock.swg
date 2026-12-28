#global private

using Core, Core.Math

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    checkWaterSpectrumTime(device)
}

struct SpectrumClockProbe
{
    target: u32
    frequency, wholeTime, fractionalTime: f32
}

#[Swag.Shader(.Compute), Swag.Workgroup(1)]
func sampleSpectrumClock(push: SpectrumClockProbe)
{
    Shading.writableAt!{Shading.F32x2}(push.target)[0] = Shading.waterSpectrumRotation(push.frequency, push.wholeTime, push.fractionalTime)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let code = Swag.shaderOf(sampleSpectrumClock)
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: code}})
    defer gpu.destroyPipeline(pipeline)
    const Bytes = #sizeof(Shading.F32x2)
    let value    = expect gpu.createBuffer({size: Bytes, usage: .Storage | .CopySource}, [])
    let readback = expect gpu.createBuffer({size: Bytes, usage: .CopyDest, memory: .Readback}, [])
    let entry    = expect gpu.createBufferDescriptor(value, 0, 0)
    defer
    {
        gpu.destroyDescriptor(entry)
        gpu.destroyBuffer(readback)
        gpu.destroyBuffer(value)
    }

    const Time = 604800_f64 + 1.0_f64 / 60
    let whole = cast(f32, Time)
    let fraction = cast(f32, Time - whole)
    for frequency in [-21.2_f32, -4.7, -0.26, 0.11, 0.87, 2.8, 24.9]
    {
        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(value, .AnyRead, .ShaderWrite))
        commands.setPipeline(pipeline)
        commands.setPushConstants(SpectrumClockProbe{entry.index, frequency, whole, fraction})
        commands.dispatch(1)
        commands.barrier(Barrier.ofBuffer(value, .ShaderWrite, .CopySource))
        commands.copyBuffer(value, 0, readback, 0, Bytes)
        commands.barrier(Barrier.ofBuffer(value, .CopySource, .AnyRead))
        expect gpu.wait(expect submitList(gpu, ref commands))
        expect gpu.invalidateBuffer(readback, 0, Bytes)
        var phase: [2] f32
        Memory.copy(ref phase, (expect gpu.mapBuffer(readback)).buffer, Bytes)
        let angle = Math.wrap(frequency * Time, -ConstF64.Pi, ConstF64.Pi)
        Swag.check(Math.abs(phase[0] - Math.cos(angle)) < 0.00002 and Math.abs(phase[1] - Math.sin(angle)) < 0.00002,
                   Format.toString("Spectrum frequency %: Vulkan phase % %, reference % %",
                                   frequency, phase[0], phase[1], Math.cos(angle), Math.sin(angle)))
    }
}
