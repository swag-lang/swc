#global #[Swag.StrictSafety]
#global private

using Core

// A document kept in memory, with the layers it refers to.
struct MemorySource
{
    paths: Array!{String}
    texts: Array!{String}
}

impl MemorySource
{
    mtd add(path, content: string)
    {
        .paths.add(String.from(path))
        .texts.add(String.from(content))
    }
}

impl Usd.IAssetSource for MemorySource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        for ref candidate, index in .paths where deref candidate == path
        {
            var result: #returntype
            result.add(cast([..] const u8, .texts[index].toString()))
            return result
        }

        fail Errors.FileNotFoundError{"no such file"}
    }
}

func compose(content: string, source: *MemorySource)->Usd.Composition
{
    let text  = Format.toString("#usda 1.0\n%", content)
    let layer = expect Usd.readLayer(cast([..] const u8, text.toString()), "root.usda")
    return expect Usd.compose(layer, source)
}

func composeText(content: string)->Usd.Composition
{
    var source: MemorySource
    return compose(content, ref source)
}

// Returns the value of an attribute as text, "-" for an attribute that is not there.
func valueOf(stage: Usd.Composition, prim, name: string)->String
{
    let index = stage.layer.findPrim(prim)
    Swag.require(index != Usd.NoPrim)
    for ref property in stage.layer.prims[index].properties where property.name == name
    {
        return Format.toString("%", property.value.number(0))
    }

    return String.from("-")
}

// Sublayers are weaker than the layer that names them, and their times are moved.
#test
{
    var source: MemorySource
    source.add("a.usda", "#usda 1.0\ndef \"P\" {\n int a = 1\n int b = 1\n double x.timeSamples = { 0: 1, 5: 2 }\n}\n")
    let stage = compose("(\n subLayers = [@./a.usda@ (offset = 10; scale = 2)]\n)\nover \"P\" {\n int a = 2\n}\n", ref source)
    Swag.require(stage.missing.isEmpty())
    Swag.require(valueOf(stage, "/P", "a") == "2")
    Swag.require(valueOf(stage, "/P", "b") == "1")

    let prim = ref stage.layer.prims[stage.layer.findPrim("/P")]
    for ref property in prim.properties where property.name == "x"
    {
        Swag.require(property.samples.times.count == 2)
        Swag.require(property.samples.times[0] == 10)
        Swag.require(property.samples.times[1] == 20)
    }
}

// An arc inside a layer stack takes its own offset, not the one of the sublayer that authors it, as
// OpenUSD does.
#test
{
    const Animated = "def \"A\" {\n double x.timeSamples = { 0: 0, 4: 4 }\n}\n"
    for arc in ["references", "payload"]
    {
        for item in [{inRoot: Animated, inSub: "", offset: "", first: 0.0},
                     {inRoot: "", inSub: Animated, offset: "", first: 10.0},
                     {inRoot: "", inSub: Animated, offset: " (offset = 100)", first: 110.0}]
        {
            var source: MemorySource
            let sub = Format.toString("#usda 1.0\n%def \"B\" (\n % = </A>%\n) {\n}\n", item.inSub, arc, item.offset)
            source.add("a.usda", sub.toString())
            let stage = compose(Format.toString("(\n subLayers = [@./a.usda@ (offset = 10)]\n)\n%", item.inRoot).toString(), ref source)
            Swag.require(stage.missing.isEmpty())

            let prim  = ref stage.layer.prims[stage.layer.findPrim("/B")]
            var found = false
            for ref property in prim.properties where property.name == "x"
            {
                found = true
                Swag.require(property.samples.times[0] == item.first and property.samples.times[1] == item.first + 4, arc)
            }

            Swag.require(found, arc)
        }
    }
}

// Local, inherits, variants, references and specializes, from the strongest to the weakest.
#test
{
    let stage = composeText("""

        class "I" {
        int a = 2
        int b = 2
        }
        class "S" {
        int a = 5
        int b = 5
        int c = 5
        int d = 5
        int e = 5
        }
        def "R" {
        int a = 4
        int b = 4
        int c = 4
        int d = 4
        }
        def "P" (
        inherits = </I>
        references = </R>
        specializes = </S>
        variants = { string v = "x" }
        prepend variantSets = "v"
        ) {
        int a = 1
        variantSet "v" = {
        "x" {
        int a = 3
        int b = 3
        int c = 3
        }
        }
        }

        """)
    Swag.require(stage.missing.isEmpty())
    Swag.require(valueOf(stage, "/P", "a") == "1")
    Swag.require(valueOf(stage, "/P", "b") == "2")
    Swag.require(valueOf(stage, "/P", "c") == "3")
    Swag.require(valueOf(stage, "/P", "d") == "4")
    Swag.require(valueOf(stage, "/P", "e") == "5")
    Swag.require(stage.layer.findPrim("/I") == Usd.NoPrim)
}

// A reference moves the targets into the scene, and the assets are found from their own layer.
#test
{
    var source: MemorySource
    source.add("sub/m.usda", "#usda 1.0\n(\n defaultPrim = \"M\"\n)\ndef \"M\" {\n rel r = </M/G>\n asset t = @./t.png@\n def \"G\" {}\n}\n")
    let stage = compose("def \"A\" (\n payload = @./sub/m.usda@\n) {\n}\n", ref source)
    let prim  = ref stage.layer.prims[stage.layer.findPrim("/A")]
    Swag.require(stage.layer.findPrim("/A/G") != Usd.NoPrim)
    var checks = 0
    for ref property in prim.properties
    {
        if property.name == "r"
        {
            Swag.require(property.targets.explicit[0] == "/A/G")
            checks += 1
        }
        else if property.name == "t"
        {
            Swag.require(property.value.text() == "sub/t.png")
            checks += 1
        }
    }

    Swag.require(checks == 2)
}

// Missing layers, missing prims, cycles and broken layers are told, and the rest is composed.
#test
{
    var source: MemorySource
    source.add("broken.usda", "#usda 1.0\ndef \"")
    source.add("m.usda", "#usda 1.0\ndef \"M\" {}\n")
    let stage = compose("""

        def "A" (references = @none.usda@) {
        int a = 1
        }
        def "B" (references = @m.usda@</Nope>) {
        int a = 1
        }
        def "C" (references = </D>) {
        int a = 1
        }
        def "D" (references = </C>) {
        int a = 1
        }
        def "E" (references = @broken.usda@</E>) {
        int a = 1
        }

        """, ref source)
    Swag.require(stage.missing.count >= 4)
    for path in ["/A", "/B", "/C", "/D", "/E"]
    {
        Swag.require(valueOf(stage, path, "a") == "1")
    }
}

// Instances of the same thing share the prims of the first one.
#test
{
    let stage  = composeText("""

        class "M" {
        def "G" {}
        }
        def "A" (
        instanceable = true
        references = </M>
        ) {
        }
        def "B" (
        instanceable = true
        references = </M>
        ) {
        }

        """)
    let first  = stage.layer.findPrim("/A")
    let second = stage.layer.findPrim("/B")
    Swag.require(stage.layer.prims[first].prototype == Usd.NoPrim)
    Swag.require(stage.layer.prims[first].children.count == 1)
    Swag.require(stage.layer.prims[second].prototype == first)
}

// Prims that are inactive or only `over` are left out.
#test
{
    let stage = composeText("def \"A\" (\n active = false\n) {\n}\nover \"B\" {\n}\ndef \"C\" {\n}\n")
    Swag.require(stage.layer.findPrim("/A") == Usd.NoPrim)
    Swag.require(stage.layer.findPrim("/B") == Usd.NoPrim)
    Swag.require(stage.layer.findPrim("/C") != Usd.NoPrim)
}

func isReadRefused(source: Usd.IAssetSource, path: string)->bool
{
    discard catch source.read(path) as error
    {
        discard error
        return true
    }

    return false
}

// A document cannot read outside its directory.
#test
{
    var none = Usd.FileSource.create(null, Swag.U64.Max, 0)
    Swag.require(isReadRefused(ref none, "a.usda"))

    var source = Usd.FileSource.create("sub", Swag.U64.Max, 0)
    for path in ["../a.usda", "x/../../a.usda", "/etc/hostname", "https://example.com/a.usda"]
    {
        Swag.require(isReadRefused(ref source, path))
    }
}

// A small stage whose references double at each level, or that refers to itself, neither exhausts
// memory nor time: it is refused, or composed without the arcs past the limits.
#test
{
    // Composes `content`, and returns the prims it holds, zero when it is refused.
    func primsOf(content: string)->u64
    {
        let text   = Format.toString("#usda 1.0\n%", content)
        let layer  = expect Usd.readLayer(cast([..] const u8, text.toString()), "root.usda")
        var source: MemorySource
        var error:  Swag.Error
        let result = catch Usd.compose(layer, ref source, {maxPrims: 100000}) into error orelse {}
        return error.value() ? 0 : result.layer.prims.count
    }

    // Each prim holds two children that refer to the previous one: 2 to the 40th prims.
    var tree: String
    tree.append("def \"L0\" {\n}\n")
    for level in 40
    {
        tree.append(Format.toString("def \"L%\" {\n def \"A\" (references = </L%>) {}\n def \"B\" (references = </L%>) {}\n}\n", level + 1, level, level))
    }

    Swag.require(primsOf(tree) <= 100000)

    // Each prim refers twice to the previous one through a class, on the same prim.
    var fan: String
    fan.append("def \"L0\" {\n int a = 1\n}\n")
    for level in 40
    {
        fan.append(Format.toString("def \"L%\" (\n inherits = </L%>\n references = </L%>\n) {}\n", level + 1, level, level))
    }

    Swag.require(primsOf(fan) <= 100000)

    // A chain deeper than the arc limit, and prims that refer to themselves and to their children.
    var chain: String
    chain.append("def \"L0\" {\n int a = 1\n}\n")
    for level in 1000
    {
        chain.append(Format.toString("def \"L%\" (references = </L%>) {}\n", level + 1, level))
    }

    Swag.require(primsOf(chain) <= 100000)
    Swag.require(primsOf("def \"A\" (references = </A>) {\n def \"B\" (references = </A>) {}\n}\n") <= 100000)
    Swag.require(primsOf("def \"A\" (inherits = </B>) {}\ndef \"B\" (references = </A>) {\n def \"C\" (specializes = </B>) {}\n}\n") <= 100000)
}
