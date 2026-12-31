#global #[Swag.StrictSafety]
#global private

using Core, Gpu.Vulkan

func composeLayer(layer: Usd.Layer, limits: Usd.ReadLimits = {})->Usd.Composition fail
{
    var source = Usd.FileSource.create(null, Swag.U64.Max, 0)
    return try Usd.compose(layer, ref source, limits)
}

func composeText(content: string)->Usd.Composition
{
    let text = Format.toString("#usda 1.2\n%", content)
    return expect composeLayer(expect Usd.readLayer(cast([..] const u8, text.toString()), "root.usda"))
}

func numbersOf(value: Usd.Value)->String
{
    var result: #returntype
    let count = value.bytes.count / Usd.componentSize(Usd.elementLayout(value.type).kind)
    for index in count
    {
        result += Format.toString(index ? " %" : "%", value.number(index))
    }

    return result
}

// The edits of a crate apply to the referenced array: literals, elements, sizes and tokens. The
// expected arrays are those of OpenUSD.
#test
{
    let bytes = expect File.readAllBytes(testFixturePath("arrayedit.usdc"))
    let stage = expect composeLayer(expect Usd.readLayer(bytes.toSlice(), "arrayedit.usdc"))
    let prim  = ref stage.layer.prims[stage.layer.findPrim("/P")]
    Swag.require(stage.missing.isEmpty())
    Swag.require(numbersOf(prim.property("i")!.value) == "4 7 1 9 1 5 3 3 3")
    Swag.require(numbersOf(prim.property("p")!.value) == "1 2 3 1 1 1 0 0 0")
    Swag.require(numbersOf(prim.property("l")!.value) == "0 3 6 9 12 15 18 21 24 27 30 33 36 39 42 45 48 51")
    Swag.require(numbersOf(prim.property("n")!.value) == "5")

    let tokens = ref prim.property("t")!.value.strings
    Swag.require(tokens.count == 2 and tokens[0] == "a" and tokens[1] == "c")
}

// The same edits in text, over a constant array and over samples.
#test
{
    let stage   = composeText("""

        def "Base" {
        int[] a = [1, 2, 3]
        int[] b = [1, 2]
        int[] c.timeSamples = { 1: [1, 2], 2: [5] }
        int[] d.timeSamples = { 0: [1], 2: [5] }
        }
        def "P" (references = </Base>) {
        int[] a = edit [prepend 0; write [1] to [3]; erase [-1]; insert 5 at [-1]; resize 6 fill 8; maxsize 5]
        int[] b.timeSamples = { 1: edit [append 4], 2: [7] }
        int[] c = edit [append 4]
        int[] d.timeSamples = { 1: edit [append 4], 3: edit [append 5] }
        int[] e = edit [write 9 to [0]; append 4]
        }

        """)
    let prim    = ref stage.layer.prims[stage.layer.findPrim("/P")]
    let samples = func|prim|(name: string)->String
    {
        var result: String
        let source = ref prim.property(name)!.samples
        for time, index in source.times
        {
            result += Format.toString("%: %; ", time, numbersOf(source.values[index]))
        }

        return result
    }

    Swag.require(stage.missing.isEmpty())
    Swag.require(numbersOf(prim.property("a")!.value) == "0 1 5 2 8")
    Swag.require(samples("b") == "1: 1 2 4; 2: 7; ")
    Swag.require(numbersOf(prim.property("b")!.value) == "1 2")
    Swag.require(samples("c") == "1: 1 2 4; 2: 5 4; ")
    Swag.require(samples("d") == "0: 1 4; 1: 1 4; 2: 5 4; 3: 5 5; ")
    Swag.require(numbersOf(prim.property("e")!.value) == "4")
}

// An edit that is not valid is told and leaves the array; one that makes too many elements fails.
#test
{
    let stage = composeText("def \"P\" {\n int[] a = edit [polish 4]\n}\n")
    Swag.require(stage.missing.count == 1)

    let huge  = "#usda 1.2\ndef \"P\" {\n int[] a = edit [minsize 4000000000000]\n}\n"
    let layer = expect Usd.readLayer(cast([..] const u8, huge), "root.usda")
    requireError(try composeLayer(layer), Errors.OverflowError)
}

// Damaged edits fail or compose, and never go out of bounds.
#test
{
    let bytes = expect File.readAllBytes(testFixturePath("arrayedit.usdc"))
    for index in bytes.count
    {
        for mask in [0x01_u8, 0x80, 0xFF]
        {
            var damaged = bytes
            damaged[index] ^= mask
            catch
            {
                let layer = try Usd.readLayer(damaged.toSlice(), "arrayedit.usdc", {maxValueBytes: 1 << 22})
                discard try composeLayer(layer, {maxValueBytes: 1 << 22})
            }
        }
    }
}
