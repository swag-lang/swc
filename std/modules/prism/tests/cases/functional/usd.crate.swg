#global private

using Core, Core.Math, Gpu.Vulkan

func readFixture(name: string)->Array!{u8} => expect File.readAllBytes(testFixturePath(name))

func readLayer(name: string)->Usd.Layer
{
    let bytes = readFixture(name)
    return expect Usd.readCrate(bytes.toSlice(), name)
}

// Returns the message of the failure that reading `bytes` reports, empty when they are valid.
func readFailure(bytes: [..] const u8, limits: Usd.ReadLimits = {})->String
{
    var error: Swag.Error
    discard catch Usd.readCrate(bytes, "test.usdc", limits) into error
    return error.value() != null ? Errors.message(error.value()) : ""
}

func writeFailure(layer: Usd.Layer)->String
{
    var error: Swag.Error
    discard catch Usd.writeCrate(layer) into error
    return error.value() != null ? Errors.message(error.value()) : ""
}

// Checks that `decodeIntegers` returns what `encodeIntegers` was given.
func requireIntegers!{T}(values: [..] const T)
{
    let coded = expect Usd.encodeIntegers(values)
    var decoded: Array!{T}
    decoded.resize(values.count)
    expect Usd.decodeIntegers(decoded.toSlice(), coded.toSlice())
    for value, index in values
    {
        Swag.require(decoded[index] == value)
    }
}

// Writes one attribute, reads it back, and requires the same bytes. Returns the size of the file.
func requireValue(typeName: string, value: Usd.Value)->u64
{
    var layer = Usd.Layer.create()
    let prim  = layer.addPrim(0, "P", "Scope")
    layer.prims[prim].addAttribute("x", typeName, value)
    let bytes = expect Usd.writeCrate(layer)
    let read  = expect Usd.readCrate(bytes.toSlice(), "")
    let found = unwrap read.prims[1].property("x")
    Swag.require(found.typeName == typeName)
    Swag.require(found.value.type == value.type and found.value.isArray == value.isArray)
    Swag.require(found.value.bytes.count == value.bytes.count)
    if value.bytes.count
    {
        Swag.require(Memory.compare(found.value.bytes.storage(), value.bytes.storage(), value.bytes.count) == 0)
    }

    return bytes.count
}

// The layer of the legacy fixtures, whatever the version that stored it.
func requireLegacy(name: string)
{
    let layer = readLayer(name)
    Swag.require(layer.field("defaultPrim")!.text() == "World")
    Swag.require(layer.field("metersPerUnit")!.number(0) == 0.01)

    let world = ref layer.prims[layer.findPrim("/World")]
    Swag.require(world.typeName == "Xform" and world.specifier == .Def)
    Swag.require(world.references.isExplicit and world.references.explicit[0].asset == "a.usd")
    Swag.require(world.references.explicit[0].primPath == "/A" and world.references.explicit[0].offset.scale == 1)
    Swag.require(world.payloads.isExplicit and world.payloads.explicit[0].primPath == "/B")
    Swag.require(world.variantSelections[0].variantSet == "size" and world.variantSelections[0].variant == "big")
    Swag.require(world.field("customData")!.entries[0].value.entries[0].value.number(2) == 3)

    let move = ref world.property("xformOp:translate")!.samples
    Swag.require(move.times.count == 2 and move.times[1] == 24 and move.values[1].number(2) == 3.5)

    let quad = ref layer.prims[layer.findPrim("/World/Quad")]
    Swag.require(quad.property("points")!.value.count() == 4 and quad.property("points")!.value.number(6) == 1)
    Swag.require(quad.property("faceVertexIndices")!.value.number(3) == 3)
    Swag.require(quad.property("material:binding")!.isRelationship)
    Swag.require(quad.property("material:binding")!.targets.explicit[0] == "/World/Looks/Red")

    let red = ref layer.prims[layer.findPrim("/World/Looks/Red")]
    Swag.require(red.property("outputs:surface")!.targets.explicit[0] == "/World/Looks/Red/Shader.outputs:surface")

    let set = ref world.variantSets[0]
    Swag.require(set.name == "size" and set.variants.count == 2)
    for ref variant in set.variants
    {
        let content = ref layer.prims[variant.prim]
        Swag.require(content.property("radius")!.value.number(0) == (variant.name == "big" ? 5 : 1))
        Swag.require(content.children.count == (variant.name == "big" ? 1 : 0))
    }
}

// Integers survive their coding at every width, and at the ends of their range.
#test
{
    let small: [5] u32 = [0, 1, 300, 100000, Swag.U32.Max]
    let large: [6] u64 = [5, 0, Swag.U64.Max, 1_u64 << 40, 1_u64 << 63, 7]
    requireIntegers!{u32}(small)
    requireIntegers!{u64}(large)

    // Chunks of four codes with every remainder.
    for count in 1 to 9
    {
        var values: Array!{u32}
        for index in count
        {
            values.add(cast(u32, index * index * 40000))
        }

        requireIntegers!{u32}(values.toSlice())
    }
}

// Every numeric representation keeps its bits, inlined, raw or compressed.
#test
{
    discard requireValue("double", Usd.Value.ofElements!{f64}(.Double, [0.1], false))
    discard requireValue("double", Usd.Value.ofElements!{f64}(.Double, [0.5], false))
    discard requireValue("double", Usd.Value.ofElements!{f64}(.Double, [1e300], false))
    discard requireValue("double", Usd.Value.ofElements!{f64}(.Double, [Swag.F64.Inf], false))
    discard requireValue("int64", Usd.Value.ofElements!{s64}(.Int64, [-5], false))
    discard requireValue("int64", Usd.Value.ofElements!{s64}(.Int64, [1_s64 << 40], false))
    discard requireValue("uint64", Usd.Value.ofElements!{u64}(.UInt64, [Swag.U64.Max], false))
    discard requireValue("half2", Usd.Value.ofElements!{u16}(.Vec2h, [0x3C01, 0x8000], false))
    discard requireValue("float3", Usd.Value.ofElements!{f32}(.Vec3f, [-128, 127, 0], false))
    discard requireValue("float3", Usd.Value.ofElements!{f32}(.Vec3f, [-129, 0.5, 0], false))
    discard requireValue("half3", Usd.Value.ofElements!{u16}(.Vec3h, [0x3C00, 0xC000, 0], false))
    discard requireValue("int4", Usd.Value.ofElements!{s32}(.Vec4i, [1, -2, 3, 127], false))
    discard requireValue("quatf", Usd.Value.ofElements!{f32}(.Quatf, [0, 0, 0, 1], false))
    discard requireValue("matrix2d", Usd.Value.ofElements!{f64}(.Matrix2d, [2, 0, 0, -3], false))
    discard requireValue("matrix2d", Usd.Value.ofElements!{f64}(.Matrix2d, [2, 1, 0, -3], false))
    discard requireValue("timecode", Usd.Value.ofElements!{f64}(.TimeCode, [2], false))
    discard requireValue("duration", Usd.Value.ofElements!{f64}(.Double, [2], false))
    discard requireValue("int[]", Usd.Value{type: .Int, isArray: true})

    var integral: Array!{f32}
    var few:      Array!{f32}
    var many:     Array!{f32}
    var order:    Array!{s32}
    for index in 4000
    {
        integral.add(cast(f32, index))
        few.add(cast(f32, index % 7) * 0.1)
        many.add(Math.sqrt(cast(f32, index)))
        order.add(cast(s32, index) - 2000)
    }

    Swag.require(requireValue("float[]", Usd.Value.ofElements!{f32}(.Float, integral.toSlice(), true)) < 1000)
    Swag.require(requireValue("float[]", Usd.Value.ofElements!{f32}(.Float, few.toSlice(), true)) < 1000)
    Swag.require(requireValue("float[]", Usd.Value.ofElements!{f32}(.Float, many.toSlice(), true)) > 16000)
    Swag.require(requireValue("int[]", Usd.Value.ofElements!{s32}(.Int, order.toSlice(), true)) < 1000)

    // A negative zero is not the integer zero, and a not-a-number is not a number.
    integral[5] = -0.0
    integral[6] = Swag.F32.NaN
    discard requireValue("float[]", Usd.Value.ofElements!{f32}(.Float, integral.toSlice(), true))
}

// Files of the first versions, which nothing but old tools writes, and of the first compressed ones.
#test
{
    requireLegacy("legacy.usdc")
    requireLegacy("compressed05.usdc")
}

// A file by OpenUSD with every type and every arc.
#test
{
    let layer = readLayer("alltypes.usdc")
    Swag.require(layer.subLayers.count == 2 and layer.subLayers[1].asset == "./s2.usda")
    Swag.require(layer.subLayers[1].offset.offset == 3 and layer.subLayers[1].offset.scale == 0.5)
    Swag.require(layer.field("documentation")!.text() == "layer doc")

    let relocates = ref layer.field("layerRelocates")!.strings
    Swag.require(relocates.count == 4 and relocates[1] == "/T/Kid/B" and relocates[3].isEmpty())

    let prim = ref layer.prims[layer.findPrim("/T")]
    Swag.require(prim.childOrder.count == 2 and prim.childOrder[0] == "Cls" and prim.propertyOrder[1] == "b1")
    Swag.require(prim.property("l2")!.value.number(0) == -5000000000000)
    Swag.require(prim.property("ls")!.value.number(39) == 194999999999997)
    Swag.require(prim.property("il")!.value.number(299) == 299 * 299 - 50)
    Swag.require(prim.property("hl")!.value.number(2) == 0.5 and prim.property("hi")!.value.number(49) == 49)
    Swag.require(prim.property("fl")!.value.floats()[399] == 0.3)
    Swag.require(prim.property("m3")!.value.number(8) == 9.5 and prim.property("m4i")!.value.number(15) == 3)
    Swag.require(prim.property("qf")!.value.number(3) == 1 and prim.property("qf")!.value.number(0) == 2)
    Swag.require(prim.property("w3h")!.value.number(2) == 3.25 and prim.property("v3h")!.value.number(2) == 3)
    Swag.require(prim.property("as")!.value.text() == "./tex/a.png")
    Swag.require(prim.property("ass")!.value.strings[0] == "q.png" and prim.property("ass")!.value.strings[1].isEmpty())
    Swag.require(prim.property("tcs")!.value.number(1) == 2.5 and prim.property("tcs")!.value.type == .TimeCode)
    Swag.require(prim.property("pe")!.value.type == .PathExpression)
    Swag.require(prim.property("blk")!.value.type == .ValueBlock and prim.property("none")!.value.type == .Invalid)
    Swag.require(prim.property("uni")!.uniform and prim.property("cus")!.custom)
    Swag.require(prim.property("meta")!.metadata.count == 7)
    Swag.require(prim.property("tsf")!.samples.values.back().type == .ValueBlock)
    Swag.require(prim.property("tst")!.samples.values[3].text() == "t1")

    let targets = ref prim.property("rel")!.targets
    Swag.require(not targets.isExplicit and targets.prepended[0] == "/T/Kid")
    Swag.require(targets.appended[0] == "/Q/Z" and targets.deleted[0] == "/T.f")
    Swag.require(prim.property("rel0")!.targets.isExplicit and prim.property("relnone")!.targets.isEmpty())
    Swag.require(prim.property("con")!.targets.explicit[1] == "/T/Kid.x:y")

    let kid = ref layer.prims[layer.findPrim("/T/Kid")]
    Swag.require(kid.specifier == .Over and layer.prims[layer.findPrim("/T/Cls")].specifier == .Class)
    Swag.require(kid.references.prepended.count == 3 and kid.references.prepended[0].offset.scale == 2)
    Swag.require(kid.references.prepended[0].customData.count == 2)
    Swag.require(kid.references.prepended[1].asset.isEmpty() and kid.references.prepended[2].primPath.isEmpty())
    Swag.require(kid.payloads.explicit[1].offset.offset == 1 and kid.inherits.appended[0] == "/T/Cls")
    Swag.require(kid.apiSchemas.prepended.count == 2 and kid.apiSchemas.deleted[0] == "Old")
    Swag.require(kid.variantSets[0].variants.count == 3)

    // A variant set inside a variant.
    for ref variant in kid.variantSets[0].variants where variant.name == "x"
    {
        let inner = ref layer.prims[variant.prim].variantSets[0]
        Swag.require(inner.name == "b" and layer.prims[inner.variants[0].prim].property("dv")!.value.number(0) == 9)
        Swag.require(layer.pathOf(inner.variants[0].prim) == "/T/Kid{a=x}{b=deep}")
    }
}

// What the writer makes of a file says the same, and so gives the same bytes again.
#test
{
    for name in ["alltypes.usdc", "legacy.usdc", "compressed05.usdc"]
    {
        let first  = expect Usd.writeCrate(readLayer(name))
        let second = expect Usd.writeCrate(expect Usd.readCrate(first.toSlice(), name))
        Swag.require(first.count == second.count)
        Swag.require(Memory.compare(first.storage(), second.storage(), first.count) == 0)
    }
}

// A file asks for the oldest version that has its values, and stores equal values once.
#test
{
    var numbers: Array!{f32}
    for index in 3000
    {
        numbers.add(Math.sqrt(cast(f32, index)))
    }

    var layer = Usd.Layer.create()
    let prim  = layer.addPrim(0, "P", "Mesh")
    layer.prims[prim].addAttribute("a", "float3[]", Usd.Value.ofElements!{f32}(.Vec3f, numbers.toSlice(), true))
    let one = expect Usd.writeCrate(layer)
    layer.prims[prim].addAttribute("b", "float3[]", Usd.Value.ofElements!{f32}(.Vec3f, numbers.toSlice(), true))
    let two = expect Usd.writeCrate(layer)
    Swag.require(one[9] == 8 and two.count < one.count + 100)

    layer.prims[prim].addAttribute("t", "timecode", Usd.Value.ofElements!{f64}(.TimeCode, [2], false))
    let timed = expect Usd.writeCrate(layer)
    Swag.require(timed[9] == 9)
}

// A layer a crate cannot hold is refused by name.
#test
{
    var layer = Usd.Layer.create()
    let prim  = layer.addPrim(0, "bad name", "Mesh")
    Swag.require(writeFailure(layer).contains("bad name"))

    layer.prims[prim].name = "Good"
    layer.prims[prim].inherits.added.add("relative")
    Swag.require(writeFailure(layer).contains("relative"))

    layer.prims[prim].inherits = {}
    layer.prims[prim].addAttribute("x", "int", {})
    layer.prims[prim].addAttribute("x", "int", {})
    Swag.require(writeFailure(layer).contains("\"x\""))
}

// Files that are cut or damaged fail or give a layer, and never more than the limits allow.
#test
{
    let limits: Usd.ReadLimits = {maxPrims: 1000, maxProperties: 10000, maxValueBytes: 4 * 1024 * 1024, maxDepth: 32}
    Swag.require(not readFailure([]).isEmpty())
    for name in ["legacy.usdc", "compressed05.usdc", "alltypes.usdc"]
    {
        let source = readFixture(name)
        Swag.require(readFailure(source.toSlice(), limits).isEmpty())
        for step in 200_u32
        {
            // The table of sections ends the file.
            let count = source.count * step / 200
            Swag.require(not readFailure(source.toSlice()[until count], limits).isEmpty())
        }

        var damaged = source
        var state   = 0x1234_5678_u32
        for round in 3000
        {
            state = state * #wrap 1664525 + #wrap 1013904223
            let at   = cast(u64, state >> 8) % source.count
            let kept = damaged[at]
            damaged[at] = round % 3 == 0 ? 0xFF_u8 : kept ^ cast(u8, 1 << (state >> 5 & 7))
            discard readFailure(damaged.toSlice(), limits)
            if round % 4
            {
                damaged[at] = kept
            }

            if round % 64 == 0
            {
                damaged = source
            }
        }
    }
}

// Limits hold whatever the file repeats.
#test
{
    let source = readFixture("alltypes.usdc")
    Swag.require(readFailure(source.toSlice(), {maxPrims: 3}).contains("3 prims"))
    Swag.require(readFailure(source.toSlice(), {maxProperties: 3}).contains("3 properties"))
    Swag.require(readFailure(source.toSlice(), {maxValueBytes: 1000}).contains("limit"))
    Swag.require(readFailure(source.toSlice(), {maxDepth: 1}).contains("nested"))
}

// A dictionary that contains itself is refused, not followed.
#test
{
    var layer = Usd.Layer.create()
    var inner: Usd.Value
    inner.type = .Dictionary
    inner.entries.add(Usd.DictionaryEntry{"leaf", "bool", Usd.Value.ofElements!{bool}(.Bool, [true], false)})
    var outer: Usd.Value
    outer.type = .Dictionary
    outer.entries.add(Usd.DictionaryEntry{"inner", "dictionary", inner})
    layer.metadata.add(Usd.Field{"customLayerData", outer})
    var bytes = expect Usd.writeCrate(layer)
    Swag.require(readFailure(bytes.toSlice()).isEmpty())

    // Values start after the header, the innermost first: a count, a name, the relative offset of
    // a reference, and the reference. The entry of the inner dictionary now refers to it.
    let start = Usd.CrateBootstrapBytes
    let rep   = Usd.CrateRep.make(cast(u8, Usd.ValueType.Dictionary), 0, start)
    Memory.copy(ref bytes[start + 20], cast([*] const u8, ref rep.raw), 8)
    Swag.require(readFailure(bytes.toSlice()).contains("contains itself"))
}

// A list operation that names itself, or another that leads back to it, is refused, and a chain of
// them counts against the depth limit.
#test
{
    const Code = cast(u8, Usd.ValueType.UnregisteredListOp)

    // One list per field, stored one after the other from the end of the header: a byte of bits, a
    // count, then the relative offset of the reference of the item and that reference.
    var layer = Usd.Layer.create()
    for name, index in ["a", "b", "c"]
    {
        var items: Usd.Value
        items.type    = .Unregistered
        items.isArray = true
        items.strings.add(Format.toString("item%", index))
        var list: Usd.Value
        list.type = .UnregisteredListOp
        list.entries.add(Usd.DictionaryEntry{"add", "", items})
        layer.metadata.add(Usd.Field{name, list})
    }

    let written = expect Usd.writeCrate(layer)
    Swag.require(readFailure(written.toSlice()).isEmpty())

    const Stride = 32_u64
    let start = Usd.CrateBootstrapBytes
    for index in 3
    {
        Swag.require(written[start + index * Stride + 1] == 1 and written[start + index * Stride + 9] == 8)
    }

    // Makes the item of the list `from` refer to the list `to`.
    func link(bytes: *Array!{u8}, list, target: u64)
    {
        var rep = Usd.CrateRep.make(Code, 0, Usd.CrateBootstrapBytes + target * Stride)
        Memory.copy(ref bytes[Usd.CrateBootstrapBytes + list * Stride + 17], cast([*] const u8, ref rep.raw), 8)
    }

    var self = written
    link(ref self, 0, 0)
    Swag.require(readFailure(self.toSlice()).contains("contains itself"))

    var pair = written
    link(ref pair, 0, 1)
    link(ref pair, 1, 0)
    Swag.require(readFailure(pair.toSlice()).contains("contains itself"))

    var chain = written
    link(ref chain, 0, 1)
    link(ref chain, 1, 2)
    Swag.require(readFailure(chain.toSlice()).isEmpty())
    Swag.require(readFailure(chain.toSlice(), {maxDepth: 2}).contains("2 nested values"))
}

// A value of a type of a later version is left out, and its place is told once for each type.
#test
{
    let bytes = readFixture("legacy.usdc")
    var told  = 0
    for index in bytes.count where bytes[index] != 99
    {
        var changed = bytes
        changed[index] = 99

        var error: Swag.Error
        let layer = catch Usd.readCrate(changed.toSlice(), "legacy.usdc", {maxValueBytes: 1 << 22}) into error orelse {}
        for ref message in layer.ignored where message.startsWith("values of the unknown type 99 are left out, as \"")
        {
            told += 1
        }
    }

    Swag.require(told > 0)
}

// The limits of an import follow its options, without wrapping around.
#test
{
    let small = Usd.ReadLimits.ofImport({maxInputBytes: 1000, maxNodes: 10})
    Swag.require(small.maxPrims == 65536 + 160)
    Swag.require(small.maxProperties == small.maxPrims * 8)
    Swag.require(small.maxValueBytes == 64 * 1024 * 1024 + 4000)

    let unbounded = Usd.ReadLimits.ofImport({maxInputBytes: Swag.U64.Max, maxNodes: Swag.U64.Max})
    Swag.require(unbounded.maxPrims == Swag.U64.Max and unbounded.maxValueBytes == Swag.U64.Max)
}
