#global namespace SoftGpu.SoftGpuTests

using Swag, Core

func bits(value: f32)->u32 => cast #bit (u32, value)

// Binds the push constants and the light list of pbr.frag.
func bindPbr(binds: *TestBindings)
{
    let push: [16] u32 = [bits(0.8), bits(0.5), bits(0.3), bits(1.0),
                          bits(0.3), bits(0.4), 0, bits(1.5),
                          0, 0, 0, 0,
                          bits(0.0), bits(2.0), bits(5.0), 0]
    binds.setPush(push)
    let lights: [4 + 3 * 8] u32 = [3, 0, 0, 0,
                                   bits(2.0), bits(3.0), bits(1.0), bits(10.0), bits(1.0), bits(0.9), bits(0.8), bits(4.0),
                                   bits(-3.0), bits(1.0), bits(2.0), bits(8.0), bits(0.2), bits(0.4), bits(1.0), bits(3.0),
                                   bits(0.0), bits(6.0), bits(-2.0), bits(4.0), bits(1.0), bits(1.0), bits(1.0), bits(2.0)]
    discard binds.addBuffer(0, 2, 0, lights)
}

// A PBR fragment over a quad matches a float64 reference of the same formulas, through push
// constants, a bindless light buffer with a runtime array of structs, and a dynamic loop.
#test
{
    var module = loadModule("pbr.spv")
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    bindPbr(ref binds)

    let positions: [4] [3] f32 = [[0.0, 0.0, 0.0], [1.0, 0.5, 0.0], [-1.0, 0.0, 1.0], [0.5, 1.0, -0.5]]
    let normals:   [4] [3] f32 = [[0.0, 1.0, 0.0], [0.3, 0.9, 0.3], [-0.5, 0.7, 0.5], [0.0, 0.6, 0.8]]
    let expected:  [4] [3] f32 = [[0.490998209, 0.419701665, 0.353564751], [0.580730906, 0.496472089, 0.402810605],
                                  [0.343596993, 0.358467342, 0.410275034], [0.620150576, 0.537170557, 0.455502392]]
    var quad = SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        for c in 3
        {
            quad.inputs[l].varyings[c]     = bits(positions[l][c])
            quad.inputs[l].varyings[4 + c] = bits(normals[l][c])
        }
    }

    let itf: SoftGpu.Spirv.IBindings = ref binds
    module.runFragmentQuad(entry, itf, ref quad)
    for l in 4
    {
        for c in 3
        {
            let got = colorF(quad.outputs[l], 0, cast(u32, c))
            Swag.require(Math.abs(got - expected[l][c]) < 0.0005)
        }

        Swag.require(colorF(quad.outputs[l], 0, 3) == 1.0)
    }
}

// The interpreter reports how many instructions it executed, and its speed on the PBR shader.
#[Swag.TestTag("stress")]
#test
{
    var module = loadModule("pbr.spv")
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    bindPbr(ref binds)
    var quad = SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        quad.inputs[l].varyings[0] = bits(cast(f32, l) * 0.25)
        quad.inputs[l].varyings[5] = bits(1.0)
    }

    let itf:   SoftGpu.Spirv.IBindings = ref binds
    let runs = 2000_u32
    var watch: Time.Stopwatch
    watch.start()
    for runs
    {
        module.runFragmentQuad(entry, itf, ref quad)
    }

    let micros = Math.max(watch.elapsedMicroseconds(), 1)
    let count  = module.instructionCount()
    Console.println(Format.toString("softgpu spirv benchmark: % instructions in % us, % instructions per fragment, % million instructions per second",
                                    count,
                                    micros,
                                    count / (cast(u64, runs) * 4),
                                    count / cast(u64, micros)))
    Swag.require(count > 0)
}

// A module that uses a feature the interpreter does not run is rejected at parse time and the
// message names the feature.
#test
{
    var words = loadWords("outp.spv")

    // Header words are 5; patch the first OpFMul, a four word instruction, into OpImageSparseRead.
    var i       = 5_u64
    var patched = false
    while i < words.count
    {
        let length = words[i] >> 16
        let opcode = words[i] & 0xFFFF
        if opcode == 133
        {
            words[i] = (length << 16) | 320
            patched  = true
            break
        }

        i += cast(u64, length)
    }

    Swag.require(patched)
    let message = parseFailure(words.toSlice())
    Console.println(message)
    Swag.require(message.contains("ImageSparseRead"))

    var broken = loadWords("outp.spv")
    broken[0] = 0x12345678
    Swag.require(parseFailure(broken.toSlice()).length != 0)
}
