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
    texture: *Gpu.SoftGpu.Image.Texture
}

// A sampler that a test binds to a descriptor.
struct TestSampler
{
    set, binding, index: u32
    sampler: *Gpu.SoftGpu.Image.Sampler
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
    boundTexture: maybe *Gpu.SoftGpu.Image.Texture
    boundSampler: maybe *Gpu.SoftGpu.Image.Sampler
    boundLevel:   u32
    empty:        Array!{u8}
    addresses:    Array!{TestAddress}

    // The scene bound to every acceleration structure descriptor, and at the device address one.
    scene: maybe *const Gpu.SoftGpu.Ray.TopLevel
}

impl TestBindings
{
    // Binds `words` to the buffer at `set`, `binding` and array `index`, and returns its position.
    mtd addBuffer(set, binding, index: u32, words: [..] const u32)->u32
    {
        let position = .addZeroBuffer(set, binding, index, cast(u32, words.count))
        Memory.copy(.buffers[position].data.storage(), cast([*] const u8, words.buffer), words.count * 4)
        return position
    }

    // Gives a buffer the device address `first`.
    mtd setAddress(position: u32, first: u64)
    {
        .addresses.add({first, position})
    }

    // Binds a texture, and the mip level a storage image of the descriptor names.
    mtd addTexture(set, binding, index: u32, texture: *Gpu.SoftGpu.Image.Texture, level: u32 = 0)
    {
        .textures.add({set, binding, index, level, texture})
    }

    // Binds a sampler.
    mtd addSampler(set, binding, index: u32, sampler: *Gpu.SoftGpu.Image.Sampler)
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
        Swag.require(cast(u64, i) * 4 + 4 <= data.count)
        return cast([*] const u32, data.storage())[i]
    }

    // Reads the first `count` words of buffer number `position`.
    mtd const words(position, count: u32)->Array!{u32}
    {
        var result: #returntype
        for i in count
        {
            result.add(.word(position, i))
        }

        return result
    }

    // Writes the push constants.
    mtd setPush(words: [..] const u32)
    {
        .push.resize(cast(u64, words.count) * 4)
        Memory.copy(.push.storage(), cast([*] const u8, words.buffer), words.count * 4)
    }

    // Returns the texture entry of a descriptor, or null.
    mtd findTexture(set, binding, index: u32)->maybe *const TestTexture
    {
        for ref entry in .textures where entry.set == set and entry.binding == binding and entry.index == index
        {
            return entry
        }

        return null
    }
}

impl Gpu.SoftGpu.Spirv.IBindings for TestBindings
{
    mtd impl bufferBytes(set, binding, index: u32)->[..] u8
    {
        for ref buffer in .buffers where buffer.set == set and buffer.binding == binding and buffer.index == index
        {
            return buffer.data.toSlice()
        }

        return .empty.toSlice()
    }

    mtd impl texture(set, binding, index: u32)->maybe *Gpu.SoftGpu.Image.Texture
    {
        let entry = .findTexture(set, binding, index)
        return entry ? entry.texture : .boundTexture
    }

    mtd impl level(set, binding, index: u32)->u32
    {
        let entry = .findTexture(set, binding, index)
        return entry ? entry.level : .boundLevel
    }

    mtd impl sampler(set, binding, index: u32)->maybe *Gpu.SoftGpu.Image.Sampler
    {
        for ref entry in .samplers where entry.set == set and entry.binding == binding and entry.index == index
        {
            return entry.sampler
        }

        return .boundSampler
    }

    mtd impl accelerationStructure(_, _, _: u32)->maybe *const Gpu.SoftGpu.Ray.TopLevel => .scene

    mtd impl accelerationStructureAt(address: u64)->maybe *const Gpu.SoftGpu.Ray.TopLevel => address == 1 ? .scene : null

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

// Loads and decodes the SPIR-V fixture `name`, with checks when `checked` is set: see [[requireNoFault]].
func loadModule(name: string, checked: bool = false, loc: Swag.SourceCodeLocation = #callerlocation)->Gpu.SoftGpu.Spirv.Module
{
    let words = loadWords(name, loc)
    return expect Gpu.SoftGpu.Spirv.Module.parse(words.toSlice(), checked: checked)
}

// Prints the faults of a module.
func printFaults(module: *const Gpu.SoftGpu.Spirv.Module)
{
    for ref fault in module.faults()
    {
        Console.println(fault.message())
    }
}

// Requires that the runs of a checked module did nothing undefined, reporting what they did.
func requireNoFault(module: *const Gpu.SoftGpu.Spirv.Module, loc: Swag.SourceCodeLocation = #callerlocation)
{
    printFaults(module)
    Swag.require(module.faults().count == 0, "no fault", loc)
}

// Requires that the runs of a checked module met one fault, of `kind`, whose message holds `text`.
func requireOneFault(module: *const Gpu.SoftGpu.Spirv.Module, kind: Gpu.SoftGpu.Spirv.FaultKind, text: string, loc: Swag.SourceCodeLocation = #callerlocation)
{
    printFaults(module)
    Swag.require(module.faults().count == 1, "one fault", loc)
    Swag.require(module.faults()[0].kind == kind, "its kind", loc)
    Swag.require(module.faults()[0].message().contains(text), "its message", loc)
}

// Runs one workgroup of the compute fixture `name` with the push constants `push`, `input` at binding 0 when it
// is not empty and `outputWords` zeroed words at binding 1. Returns the message of its only fault, or an empty text.
func faultOf(name: string, outputWords: u32, push: [..] const u32, input: [..] const u32 = [], loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var module = loadModule(name, true, loc)
    var binds  = TestBindings{}
    if input.count
    {
        discard binds.addBuffer(0, 0, 0, input)
    }

    discard binds.addZeroBuffer(0, 1, 0, outputWords)
    binds.setPush(push)
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    Swag.require(module.faults().count <= 1, "one fault at most", loc)
    return module.faults().count == 0 ? String.from("") : module.faults()[0].message()
}

// Loads the words of the SPIR-V fixture `name`, which may name a subfolder of the fixtures.
func loadWords(name: string, loc: Swag.SourceCodeLocation = #callerlocation)->Array!{u32}
{
    let path  = Path.combine(Gpu.testSourceRoot(loc), "fixtures", "spirv", name)
    let bytes = expect File.readAllBytes(path)
    Swag.require(bytes.count % 4 == 0)
    var words: Array!{u32}
    words.resize(bytes.count / 4)
    Memory.copy(words.storage(), bytes.storage(), bytes.count)
    return words
}

// Returns the position of the first instruction `opcode` in `words`, from the instruction at `from`.
func findOp(words: [..] const u32, opcode: u32, from: u64 = 5)->u64
{
    var at = from
    while (words[at] & 0xFFFF) != opcode
    {
        at += words[at] >> 16
    }

    return at
}

// Runs the compute fixture `name` with one input buffer at binding 0 and one zeroed output buffer
// at binding 1, and returns the words of the output.
func runWords(name: string, input: [..] const u32, outputWords: u32, groups: u32 = 1, loc: Swag.SourceCodeLocation = #callerlocation)->Array!{u32}
{
    var module = loadModule(name, true, loc)
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    discard binds.addBuffer(0, 0, 0, input)
    let out = binds.addZeroBuffer(0, 1, 0, outputWords)
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds
    module.runCompute(entry, itf, [groups, 1, 1])
    requireNoFault(ref module)
    return binds.words(out, outputWords)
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

// Places the lanes of a quad at the centers of its four pixels, the first one at (`x`, `y`).
func placeQuad(quad: *Gpu.SoftGpu.Spirv.FragmentQuad, x: f32 = 0, y: f32 = 0)
{
    for l in 4
    {
        quad.inputs[l].fragCoord = [x + cast(f32, l & 1) + 0.5, y + cast(f32, l >> 1) + 0.5, 0.5, 1.0]
    }
}

// Runs the fragment fixture `name` over a quad whose lane `l` receives `values[l]` as the first four
// components of location 0, and returns the quad with its outputs. `undefined` tells that the shader
// does something undefined on purpose, to pin what the interpreter gives for it.
func runQuad(name: string, values: [4] f32, undefined: bool = false, loc: Swag.SourceCodeLocation = #callerlocation)->Gpu.SoftGpu.Spirv.FragmentQuad
{
    var module = loadModule(name, true, loc)
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    var quad   = Gpu.SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        quad.inputs[l].varyings[0] = bits(values[l])
    }

    placeQuad(ref quad)

    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds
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
func runShading(name: string, itf: Gpu.SoftGpu.Spirv.IBindings, words: [4] [8] u32, loc: Swag.SourceCodeLocation = #callerlocation)->Gpu.SoftGpu.Spirv.FragmentQuad
{
    var module = loadModule(name, true, loc)
    let entry  = unwrap module.entry("main")
    var quad   = Gpu.SoftGpu.Spirv.FragmentQuad{}
    placeQuad(ref quad)
    for l in 4
    {
        for i in 8
        {
            quad.inputs[l].varyings[i] = words[l][i]
        }
    }

    module.runFragmentQuad(entry, itf, ref quad)
    requireNoFault(ref module)
    return quad
}

// Returns component `c` of location `location` of an output of a lane as a float.
func colorF(output: *const Gpu.SoftGpu.Spirv.FragmentOutputs, location, c: u32)->f32
{
    return cast #bit (f32, output.colors[location * 4 + c])
}

// Decodes `words` and returns the message of the error that rejects them, empty when they decode.
func parseFailure(words: [..] const u32)->String
{
    var outcome: Swag.Error
    discard catch Gpu.SoftGpu.Spirv.Module.parse(words) into outcome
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
    var module = loadModule(name, true, loc)
    let entry  = unwrap module.entry("main")
    let itf: Gpu.SoftGpu.Spirv.IBindings = binds
    module.runCompute(entry, itf, groups)
    requireNoFault(ref module)
    return module.instructionCount()
}
