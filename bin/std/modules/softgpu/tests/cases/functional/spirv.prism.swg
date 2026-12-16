#global namespace SoftGpuTests

using Swag, Core

// Every shader of the corpus is a real Prism shader, compiled with the prelude of the Vulkan
// device by glslangValidator. They all decode.
#test
{
    let names = ["background.vert", "bloom.comp", "clustercut.comp", "cull.comp", "exposure.histogram.comp",
                 "exposure.local.comp", "exposure.resolve.comp", "fullscreen.vert", "grid.frag", "grid.vert",
                 "instancecull.comp", "jointpalette.comp", "streamingdepth.comp", "texturecook.bc7.comp",
                 "visibilitytiles.vert"]
    for name in names
    {
        let words   = loadWords(Path.combine("prism", Format.toString("%.spv", name)))
        let message = parseFailure(words.toSlice())
        if message.length != 0
        {
            Console.println(Format.toString("% failed to decode: %", name, message))
        }

        Swag.require(message.length == 0)
    }
}

func f(value: f32)->u32 => cast #bit (u32, value)

// The culling shader of the debug geometry of Prism: push constants, bindless buffer arrays that
// alias one binding, structured early exit and the box test over eight transformed corners.
#test
{
    var module = loadModule("prism/cull.comp.spv")
    let entry  = unwrap module.entry("main")
    Swag.require(entry.localSize[0] == 64)

    var binds = TestBindings{}
    let bounds: [6 * 4] u32 = [
        5, 0, 8, 0,      f(-0.5), f(-0.5), f(1.0), f(1.0),      f(0.5), f(0.5), f(2.0), f(0.1),
        5, 0, 8, 0,      f(10.0), f(0.0), f(1.0), f(1.0),       f(11.0), f(1.0), f(2.0), f(0.1)]
    let ranges: [2 * 4] u32 = [1, 2, 3, 4, f(2.0), 0, 0, 0]
    discard binds.addBuffer(0, 2, 0, bounds)
    discard binds.addBuffer(0, 2, 1, ranges)
    let args = binds.addZeroBuffer(0, 2, 2, 12)
    let push: [32] u32 = [
        f(1.0), 0, 0, 0,   0, f(1.0), 0, 0,   0, 0, f(1.0), 0,   0, 0, 0, f(1.0),
        f(100.0), f(100.0), f(0.1), 0,
        0, 1, 2, 2,
        1, 1, 0, 0]
    binds.setPush(push)

    let itf: SoftGpu.Spirv.IBindings = ref binds
    module.runCompute(entry, itf, [1, 1, 1])

    // Block 0 is on screen, block 1 is wholly to the right of the view and loses its instances.
    let expected: [8] u32 = [4, 4, 3, 0, 4, 0, 3, 128]
    for i in 8
    {
        Swag.require(binds.word(args, cast(u32, 4 + i)) == expected[i])
    }

    Swag.require(binds.word(args, 0) == 0)
}

// The vertex shader of a full screen triangle builds its corners from the vertex index.
#test
{
    var module = loadModule("prism/fullscreen.vert.spv")
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    let itf: SoftGpu.Spirv.IBindings = ref binds
    let expected: [3] [2] f32 = [[-1.0, -1.0], [3.0, -1.0], [-1.0, 3.0]]
    for v in 3
    {
        var inputs  = SoftGpu.Spirv.VertexInputs{}
        var outputs = SoftGpu.Spirv.VertexOutputs{}
        inputs.vertexIndex = cast(u32, v)
        module.runVertex(entry, itf, ref inputs, ref outputs)
        Swag.require(outputs.position[0] == expected[v][0])
        Swag.require(outputs.position[1] == expected[v][1])
        Swag.require(outputs.position[2] == 0.0)
        Swag.require(outputs.position[3] == 1.0)
    }
}
