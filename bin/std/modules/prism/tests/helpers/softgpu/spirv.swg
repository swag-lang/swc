#global internal
#global namespace SoftGpu

using Swag, Core

// A buffer that a test binds to a descriptor.
struct TestBuffer
{
    set, binding, index: u32
    data: Array!{u8}
}

// A texture that a test binds to a descriptor, with the mip level a storage image names.
struct TestTexture
{
    set, binding, index: u32
    level:   u32
    texture: *SoftGpu.Image.Texture
}

// A sampler that a test binds to a descriptor.
struct TestSampler
{
    set, binding, index: u32
    sampler: *SoftGpu.Image.Sampler
}

// A buffer that shaders reach by address.
struct TestAddress
{
    first:  u64     // Device address of the first byte.
    buffer: u32     // Position of the buffer.
}

// A test implementation of the bindings of a shader run: buffers, textures and samplers by
// descriptor and push constants.
//
// `boundTexture` and `boundSampler` answer for every descriptor that has no entry of its own.
struct TestBindings
{
    buffers:      Array!{TestBuffer}
    textures:     Array!{TestTexture}
    samplers:     Array!{TestSampler}
    push:         Array!{u8}
    boundTexture: maybe *SoftGpu.Image.Texture
    boundSampler: maybe *SoftGpu.Image.Sampler
    boundLevel:   u32
    empty:        Array!{u8}
    addresses:    Array!{TestAddress}

    // The scene bound to every acceleration structure descriptor, and at the device address one.
    scene: maybe *const SoftGpu.Ray.TopLevel
}

impl TestBindings
{
    // Binds `words` to the buffer at `set`, `binding` and array `index`, and returns its position.
    mtd addBuffer(set, binding, index: u32, words: [..] const u32)->u32
    {
        var buffer: TestBuffer
        buffer.set     = set
        buffer.binding = binding
        buffer.index   = index
        buffer.data.resize(cast(u64, words.count) * 4)
        for i in words.count
        {
            let value = words[i]
            buffer.data[i * 4 + 0] = cast(u8, value & 0xFF)
            buffer.data[i * 4 + 1] = cast(u8, (value >> 8) & 0xFF)
            buffer.data[i * 4 + 2] = cast(u8, (value >> 16) & 0xFF)
            buffer.data[i * 4 + 3] = cast(u8, (value >> 24) & 0xFF)
        }

        .buffers.add(#move buffer)
        return cast(u32, .buffers.count - 1)
    }

    // Gives a buffer the device address `first`.
    mtd setAddress(position: u32, first: u64)
    {
        .addresses.add({first, position})
    }

    // Binds a texture, and the mip level a storage image of the descriptor names.
    mtd addTexture(set, binding, index: u32, texture: *SoftGpu.Image.Texture, level: u32 = 0)
    {
        .textures.add({set, binding, index, level, texture})
    }

    // Binds a sampler.
    mtd addSampler(set, binding, index: u32, sampler: *SoftGpu.Image.Sampler)
    {
        .samplers.add({set, binding, index, sampler})
    }

    // Binds `count` zeroed words.
    mtd addZeroBuffer(set, binding, index, count: u32)->u32
    {
        var buffer: TestBuffer
        buffer.set     = set
        buffer.binding = binding
        buffer.index   = index
        buffer.data.resize(cast(u64, count) * 4)
        .buffers.add(#move buffer)
        return cast(u32, .buffers.count - 1)
    }

    // Reads word `i` of buffer number `position`.
    mtd const word(position, i: u32)->u32
    {
        let data = ref .buffers[position].data
        return cast(u32, data[i * 4 + 0]) |
               (cast(u32, data[i * 4 + 1]) << 8) |
               (cast(u32, data[i * 4 + 2]) << 16) |
               (cast(u32, data[i * 4 + 3]) << 24)
    }

    // Writes the push constants.
    mtd setPush(words: [..] const u32)
    {
        .push.resize(cast(u64, words.count) * 4)
        for i in words.count
        {
            let value = words[i]
            .push[i * 4 + 0] = cast(u8, value & 0xFF)
            .push[i * 4 + 1] = cast(u8, (value >> 8) & 0xFF)
            .push[i * 4 + 2] = cast(u8, (value >> 16) & 0xFF)
            .push[i * 4 + 3] = cast(u8, (value >> 24) & 0xFF)
        }
    }
}

impl SoftGpu.Spirv.IBindings for TestBindings
{
    mtd impl bufferBytes(set, binding, index: u32)->[..] u8
    {
        for ref buffer in .buffers
        {
            if buffer.set == set and buffer.binding == binding and buffer.index == index
            {
                return buffer.data.toSlice()
            }
        }

        return .empty.toSlice()
    }

    mtd impl texture(set, binding, index: u32)->maybe *SoftGpu.Image.Texture
    {
        for ref entry in .textures
        {
            if entry.set == set and entry.binding == binding and entry.index == index
            {
                return entry.texture
            }
        }

        return .boundTexture
    }

    mtd impl level(set, binding, index: u32)->u32
    {
        for ref entry in .textures
        {
            if entry.set == set and entry.binding == binding and entry.index == index
            {
                return entry.level
            }
        }

        return .boundLevel
    }

    mtd impl sampler(set, binding, index: u32)->maybe *SoftGpu.Image.Sampler
    {
        for ref entry in .samplers
        {
            if entry.set == set and entry.binding == binding and entry.index == index
            {
                return entry.sampler
            }
        }

        return .boundSampler
    }

    mtd impl accelerationStructure(_, _, _: u32)->maybe *const SoftGpu.Ray.TopLevel => .scene

    mtd impl accelerationStructureAt(address: u64)->maybe *const SoftGpu.Ray.TopLevel => address == 1 ? .scene : null

    mtd impl memory(address: u64, first: *u64)->[..] u8
    {
        for ref entry in .addresses
        {
            let data = ref .buffers[entry.buffer].data
            if address >= entry.first and address - entry.first < data.count
            {
                deref first = entry.first
                return data.toSlice()
            }
        }

        return .empty.toSlice()
    }

    mtd impl pushConstants()->[..] const u8
    {
        return .push.toSlice()
    }
}

// Loads and decodes the SPIR-V fixture `name`.
func loadModule(name: string, loc: Swag.SourceCodeLocation = #callerlocation)->SoftGpu.Spirv.Module
{
    let words = loadWords(name, loc)
    return expect SoftGpu.Spirv.Module.parse(words.toSlice())
}

// Loads and decodes the SPIR-V fixture `name` with checks: see [[requireNoFault]].
func loadCheckedModule(name: string, loc: Swag.SourceCodeLocation = #callerlocation)->SoftGpu.Spirv.Module
{
    let words = loadWords(name, loc)
    return expect SoftGpu.Spirv.Module.parse(words.toSlice(), checked: true)
}

// Requires that the runs of a checked module did nothing undefined, reporting what they did.
func requireNoFault(module: *const SoftGpu.Spirv.Module)
{
    for ref fault in module.faults()
    {
        Console.println(fault.message())
    }

    Swag.require(module.faults().count == 0)
}

// Loads the words of the SPIR-V fixture `name`, which may name a subfolder of the fixtures.
func loadWords(name: string, loc: Swag.SourceCodeLocation = #callerlocation)->Array!{u32}
{
    let path  = Path.combine(Prism.testSourceRoot(loc), "fixtures", "spirv", name)
    let bytes = expect File.readAllBytes(path)
    Swag.require(bytes.count % 4 == 0)
    var words: Array!{u32}
    words.resize(bytes.count / 4)
    Memory.copy(words.storage(), bytes.storage(), bytes.count)
    return words
}

// Runs the compute fixture `name` with one input buffer at binding 0 and one zeroed output buffer
// at binding 1, and returns the words of the output.
func runWords(name: string, input: [..] const u32, outputWords: u32, groups: u32 = 1, loc: Swag.SourceCodeLocation = #callerlocation)->Array!{u32}
{
    var module = loadCheckedModule(name, loc)
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    discard binds.addBuffer(0, 0, 0, input)
    let out = binds.addZeroBuffer(0, 1, 0, outputWords)
    let itf: SoftGpu.Spirv.IBindings = ref binds
    module.runCompute(entry, itf, [groups, 1, 1])
    requireNoFault(ref module)
    var result: Array!{u32}
    for i in outputWords
    {
        result.add(binds.word(out, i))
    }

    return result
}

// Requires that `got` holds exactly the words of `expected`, reporting the first difference.
func requireWords(got: [..] const u32, expected: [..] const u32, loc: Swag.SourceCodeLocation = #callerlocation)
{
    Swag.require(got.count == expected.count)
    var mismatches = 0
    for i in expected.count
    {
        if got[i] != expected[i]
        {
            mismatches += 1
            if mismatches <= 24
            {
                Console.println(Format.toString("mismatch at word %: got %{X} expected %{X} (%)", i, got[i], expected[i], Path.fileName(loc.fileName)))
            }
        }
    }

    Swag.require(mismatches == 0)
}

// Requires that `got` holds the floats of `expected` within a relative tolerance `rel` (or an
// absolute one of `rel` near zero), reporting the differences.
func requireClose(got: [..] const u32, expected: [..] const u32, rel: f32, loc: Swag.SourceCodeLocation = #callerlocation)
{
    Swag.require(got.count == expected.count)
    var mismatches = 0
    for i in expected.count
    {
        let g         = cast #bit (f32, got[i])
        let e         = cast #bit (f32, expected[i])
        let tolerance = rel * Math.max(1.0, Math.abs(e))
        if not (Math.abs(g - e) <= tolerance)
        {
            mismatches += 1
            if mismatches <= 24
            {
                Console.println(Format.toString("close mismatch at word %: got % expected % (%)", i, g, e, Path.fileName(loc.fileName)))
            }
        }
    }

    Swag.require(mismatches == 0)
}

// Runs the fragment fixture `name` over a quad whose lane `l` receives `values[l]` as the first four
// components of location 0, and returns the quad with its outputs. `undefined` tells that the shader
// does something undefined on purpose, to pin what the interpreter gives for it.
func runQuad(name: string, values: [4] f32, undefined: bool = false, loc: Swag.SourceCodeLocation = #callerlocation)->SoftGpu.Spirv.FragmentQuad
{
    var module = loadCheckedModule(name, loc)
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    var quad   = SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        quad.inputs[l].varyings[0] = cast #bit (u32, values[l])
        quad.inputs[l].fragCoord   = [cast(f32, l & 1) + 0.5, cast(f32, l >> 1) + 0.5, 0.5, 1.0]
    }

    let itf: SoftGpu.Spirv.IBindings = ref binds
    module.runFragmentQuad(entry, itf, ref quad)
    if not undefined
    {
        requireNoFault(ref module)
    }

    return quad
}

// Runs the fragment fixture `name` over a quad with the given bindings. Lane `l` receives
// `words[l]` as the varying words of locations 0 and 1: the word of component `c` of location `n`
// is `words[l][n * 4 + c]`.
func runShading(name: string, itf: SoftGpu.Spirv.IBindings, words: [4] [8] u32, loc: Swag.SourceCodeLocation = #callerlocation)->SoftGpu.Spirv.FragmentQuad
{
    var module = loadCheckedModule(name, loc)
    let entry  = unwrap module.entry("main")
    var quad   = SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        for i in 8
        {
            quad.inputs[l].varyings[i] = words[l][i]
        }

        quad.inputs[l].fragCoord = [cast(f32, l & 1) + 0.5, cast(f32, l >> 1) + 0.5, 0.5, 1.0]
    }

    module.runFragmentQuad(entry, itf, ref quad)
    requireNoFault(ref module)
    return quad
}

// Returns component `c` of location `location` of an output of a lane as a float.
func colorF(output: *const SoftGpu.Spirv.FragmentOutputs, location, c: u32)->f32
{
    return cast #bit (f32, output.colors[location * 4 + c])
}

// Decodes `words` and returns the message of the error that rejects them, empty when they decode.
func parseFailure(words: [..] const u32)->String
{
    var outcome: Swag.Error
    discard catch SoftGpu.Spirv.Module.parse(words) into outcome
    let err = outcome.value()
    if err == null
    {
        return String.from("")
    }

    return String.from(Errors.message(err))
}

// Runs the compute fixture `name` over `groups` workgroups with the buffers and push constants
// that `binds` holds, and returns the number of instructions that it executed.
func runCompute(binds: *TestBindings, name: string, groups: [3] u32, loc: Swag.SourceCodeLocation = #callerlocation)->u64
{
    var module = loadCheckedModule(name, loc)
    let entry  = unwrap module.entry("main")
    let itf: SoftGpu.Spirv.IBindings = binds
    module.runCompute(entry, itf, groups)
    requireNoFault(ref module)
    return module.instructionCount()
}
