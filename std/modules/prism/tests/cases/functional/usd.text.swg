#global private

using Core, Core.Math

// Reads a document given without its header.
func read(body: string)->Usd.Layer fail => try Usd.readText(String.join("#usda 1.0\n", body).toSlice(), "test.usda")

// Returns the message of the failure `body` causes, empty when it reads.
func readFailure(body: string)->String
{
    discard catch read(body) as e
    {
        return Errors.message(e)
    }

    return {}
}

func requireNumbers(value: Usd.Value, expected: [..] const f64)
{
    for number, index in expected
    {
        Swag.require(value.number(index) == number)
    }

    Swag.require(value.bytes.count == expected.count * Usd.componentSize(Usd.elementLayout(value.type).kind))
}

func attribute(layer: Usd.Layer, path, name: string)->*const Usd.Property
{
    let prim = layer.findPrim(path)
    Swag.require(prim != Usd.NoPrim)
    return unwrap layer.prims[prim].property(name)
}

func write(layer: Usd.Layer)->String => expect Usd.writeText(layer)

func fixture(name: string, loc = #callerlocation)->Array!{u8}
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null and Path.fileName(directory) != "cases"
    {
        directory = Path.directoryName(directory)
    }

    let root = unwrap Path.directoryName(directory)
    return expect File.readAllBytes(Path.combine(root, "fixtures", "usda", name))
}

// A document with every kind of statement.
#test
{
    let layer = expect read(#raw """

        (
        "A comment"
        defaultPrim = "World"
        doc = '''Two
        lines'''
        metersPerUnit = 0.01; upAxis = "Z"
        customLayerData = { string tool = "x"; dictionary "nested key" = { int[] a = [1, 2] } }
        subLayers = [
        @./a.usda@ (offset = 10; scale = 2),
        @@@odd@name\@@@.usda@@@,
        ]
        )

        # Comments of each kind.
        // One.
        def Xform "World" (
        kind = "component"
        prepend apiSchemas = ["MaterialBindingAPI", "SkelBindingAPI"]
        prepend references = [@./b.usda@</Model> (offset = 1), </Inner>]
        payload = None
        inherits = <Sibling>
        variants = { string look = "red" }
        append variantSets = "look"
        )
        {
        /* Two. */ float3[] extent = [(-1, -1, -1), (1, 1, 1.5e0)]
        quatf q = (1, 2, 3, 4)
        matrix2d m = ( (1, 2), (3, 4) )
        custom uniform token t = "a\tb\x41\101"
        asset a = @tex/wood.png@
        double x.timeSamples = { 2: 5, 1: None, 0: -inf }
        double x = 4 ( interpolation = "vertex" )
        prepend double x.connect = <../Other.out>
        rel r = [</World/A>, <B.c>, <.x>]
        rel none = None
        reorder nameChildren = ["B", "A"]
        def "A" {}
        over "B" {}
        variantSet "look" = {
        "red" ( kind = "group" ) { int n = -3; def Mesh "Paint" { rel up = <../A> } }
        "blue" {}
        }
        }
        class "Shared" {}

        """)

    Swag.require(layer.field("comment")!.text() == "A comment")
    Swag.require(layer.field("defaultPrim")!.type == .Token and layer.field("defaultPrim")!.text() == "World")
    Swag.require(layer.field("documentation")!.text().count > 8 and layer.field("metersPerUnit")!.number(0) == 0.01)
    let custom = unwrap layer.field("customLayerData")
    Swag.require(custom.entries.count == 2 and custom.entries[1].name == "nested key")
    requireNumbers(custom.entries[1].value.entries[0].value, [1, 2])
    Swag.require(layer.subLayers.count == 2 and
                 layer.subLayers[0].offset.offset == 10 and
                 layer.subLayers[0].offset.scale == 2)
    Swag.require(layer.subLayers[1].asset == "odd@name@@@.usda")

    let world = ref layer.prims[layer.findPrim("/World")]
    Swag.require(world.typeName == "Xform" and world.field("kind")!.text() == "component")
    Swag.require(world.apiSchemas.prepended.count == 2 and not world.apiSchemas.isExplicit)
    Swag.require(world.references.prepended[0].asset == "./b.usda" and world.references.prepended[0].primPath == "/Model")
    Swag.require(world.references.prepended[0].offset.offset == 1 and world.references.prepended[1].primPath == "/Inner")
    Swag.require(world.payloads.isExplicit and world.payloads.explicit.isEmpty())
    Swag.require(world.inherits.explicit[0] == "/World/Sibling")
    Swag.require(world.variantSelections[0].variant == "red" and world.variantSetNames.appended[0] == "look")
    Swag.require(world.childOrder.count == 2 and world.children.count == 2)
    Swag.require(layer.prims[world.children[1]].specifier == .Over)

    requireNumbers(attribute(layer, "/World", "extent").value, [-1, -1, -1, 1, 1, 1.5])
    requireNumbers(attribute(layer, "/World", "q").value, [2, 3, 4, 1])
    requireNumbers(attribute(layer, "/World", "m").value, [1, 2, 3, 4])
    let token = attribute(layer, "/World", "t")
    Swag.require(token.custom and token.uniform and token.value.text() == "a\tbAA")
    Swag.require(attribute(layer, "/World", "a").value.text() == "tex/wood.png")

    // Four statements make one property.
    let x = attribute(layer, "/World", "x")
    Swag.require(x.samples.times.count == 3 and x.samples.times[0] == 0 and x.samples.times[2] == 2)
    Swag.require(x.samples.values[0].number(0) == Swag.F64.NegInf and x.samples.values[1].type == .ValueBlock)
    Swag.require(x.value.number(0) == 4 and Usd.findField(x.metadata.toSlice(), "interpolation")!.text() == "vertex")
    Swag.require(x.targets.prepended[0] == "/Other.out")

    let targets = ref attribute(layer, "/World", "r").targets
    Swag.require(targets.explicit[0] == "/World/A" and
                 targets.explicit[1] == "/World/B.c" and
                 targets.explicit[2] == "/World.x")
    Swag.require(attribute(layer, "/World", "none").targets.isExplicit)

    // Variant contents anchor their paths without the variant.
    let red = ref layer.prims[world.variantSets[0].variants[0].prim]
    Swag.require(red.field("kind")!.text() == "group" and red.property("n")!.value.number(0) == -3)
    let paint = red.children[0]
    Swag.require(layer.pathOf(paint) == "/World{look=red}Paint")
    Swag.require(layer.prims[paint].property("up")!.targets.explicit[0] == "/World/A")
    Swag.require(layer.prims[layer.prims[0].children[1]].specifier == .Class)
}

// The text written for a layer reads back as the same layer.
#test
{
    for name in ["constructs.usda", "types.usda"]
    {
        let source = expect Usd.readText(fixture(name).toSlice(), name)
        let text   = write(source)
        let again  = expect Usd.readText(text.toSlice(), name)
        Swag.require(again.prims.count == source.prims.count and again.metadata.count == source.metadata.count)
        for prim, index in source.prims
        {
            Swag.require(again.prims[index].name == prim.name)
            Swag.require(again.prims[index].properties.count == prim.properties.count)
            for property, order in prim.properties
            {
                let other = ref again.prims[index].properties[order]
                Swag.require(other.name == property.name and other.typeName == property.typeName)
                Swag.require(other.value.type == property.value.type)
                Swag.require(other.value.isArray == property.value.isArray)
                Swag.require(other.value.bytes.toSlice() == property.value.bytes.toSlice())
                Swag.require(other.samples.times.toSlice() == property.samples.times.toSlice())
                Swag.require(other.metadata.count == property.metadata.count)
            }
        }

        Swag.require(write(again) == text)
    }
}

// Constructs without a member of the model come back as they were, and select the format version.
#test
{
    let body  = """

        def Xform "A"
        {
        float x.spline = { 1: 5; post held }
        float[] y = edit [append 3]
        plug z = (1, "a}", @x)@)
        }

        """
    let layer = expect read(body)
    Swag.require(attribute(layer, "/A", "y").value.type == .Unregistered)
    let text = write(layer)
    Swag.require(text.startsWith("#usda 1.0\n"))
    Swag.require(text.contains("x.spline = { 1: 5; post held }") and text.contains("edit [append 3]"))
    Swag.require(text.contains("plug z = (1, \"a}\", @x)@)"))

    Swag.require(write(expect read("def \"A\" { duration d = 1 }")).startsWith("#usda 1.4\n"))
    Swag.require(write(expect read("def \"A\" { token[] d = edit [append \"a\"] }")).startsWith("#usda 1.2\n"))
}

// Numbers take the shortest text that reads back, and round like a C cast.
#test
{
    let singles: [?] f32 = [0.1, 1.0 / 3.0, 16777216, 3.4028235e38, 1e-45, -0.00012345679, 999999.94, 8388609, 5e-324]
    var layer = Usd.Layer.create()
    let prim  = layer.addPrim(0, "A", "")
    layer.prims[prim].addAttribute("f", "float[]", Usd.Value.ofElements!{f32}(.Float, singles, true))
    let text = write(layer)
    Swag.require(text.contains("[0.1, 0.33333334, 16777216, 3.4028235e+38, 1e-45, -0.00012345679, 999999.94, 8388609, 0]"))
    let again = expect Usd.readText(text.toSlice(), "")
    Swag.require(again.prims[1].properties[0].value.bytes.toSlice() == layer.prims[1].properties[0].value.bytes.toSlice())

    // Every finite half survives.
    var halves: Array!{u16}
    for bits in 65536_u32 where (bits >> 10) & 31 != 31
    {
        halves.add(cast(u16, bits))
    }

    layer.prims[prim].properties.clear()
    layer.prims[prim].addAttribute("h", "half[]", Usd.Value.ofElements!{u16}(.Half, halves.toSlice(), true))
    let packed = expect Usd.readText(write(layer).toSlice(), "")
    Swag.require(packed.prims[1].properties[0].value.bytes.toSlice() == layer.prims[1].properties[0].value.bytes.toSlice())

    // Ties of a half go to the even neighbour, and what is out of range is infinite.
    Swag.require(Usd.floatToHalf(65519.996) == 0x7BFF and Usd.floatToHalf(65520) == 0x7C00)
    Swag.require(Usd.floatToHalf(1.0 / 33554432.0) == 0 and Usd.floatToHalf(3.0 / 33554432.0) == 2)
    Swag.require(Usd.floatToHalf(2049) == 0x6800 and Usd.floatToHalf(2051) == 0x6802)

    let limits = expect read("def \"A\" { int a = -2147483648; int64 b = -9223372036854775808; uint64 c = 18446744073709551615; int d = 1.9e1; float e = 1e400 }")
    let types:  [?] string = ["a", "b", "c", "d", "e"]
    let wanted: [?] f64    = [-2147483648, -9223372036854775808, 18446744073709551615, 19, Swag.F64.Inf]
    for name, index in types
    {
        Swag.require(attribute(limits, "/A", name).value.number(0) == wanted[index])
    }
}

// Strings and asset paths keep any character through their escapes.
#test
{
    let texts:  [?] string = ["", "a\n\"", "\"\"", "a'\"", "\x01\x7F\\", "\t\r\n", "'''\"\"\"\n'", "\\x41", "é"]
    let assets: [?] string = ["", "a@b", "a@@", "@@@x", "a@@@@b", "a@@@@@@b", "é"]
    var layer              = Usd.Layer.create()
    let prim               = layer.addPrim(0, "A", "")
    var value              = Usd.Value{type: .String, isArray: true}
    value.strings.add(Usd.Value.ofToken("first").strings.toSlice())
    for text in texts
    {
        value.strings.add(text)
    }

    var paths = Usd.Value{type: .AssetPath, isArray: true}
    for path in assets
    {
        paths.strings.add(path)
    }

    layer.prims[prim].addAttribute("s", "string[]", value)
    layer.prims[prim].addAttribute("p", "asset[]", paths)
    let again = expect Usd.readText(write(layer).toSlice(), "")
    for text, index in value.strings
    {
        Swag.require(again.prims[1].properties[0].value.strings[index] == deref text)
    }

    for path, index in paths.strings
    {
        Swag.require(again.prims[1].properties[1].value.strings[index] == deref path)
    }

    // Bytes that are not UTF-8 are read as Latin-1.
    let latin = expect read("def \"A\" { string s = \"caf\\xe9\" }")
    Swag.require(attribute(latin, "/A", "s").value.text() == "café")
}

// Relative paths, from a prim and from inside a variant.
#test
{
    let layer = expect read("""

        def "A" { def "B" {
        rel r = [<.p>, <../C.x:y>, <../../D>, <.>, </E/../F>, <.r[/A/B].z>]
        variantSet "v" = { "one" { def "S" { rel up = [<../../X>, <../X>, <.p>] } rel own = <X> } }
        } }

        """)
    let wanted: [?] string = ["/A/B.p", "/A/C.x:y", "/D", "/A/B", "/F", "/A/B.r[/A/B].z"]
    for path, index in wanted
    {
        Swag.require(attribute(layer, "/A/B", "r").targets.explicit[index] == path)
    }

    let variant = layer.prims[layer.findPrim("/A/B")].variantSets[0].variants[0].prim
    Swag.require(layer.prims[variant].property("own")!.targets.explicit[0] == "/A/B/X")

    // `..` leaves the variant like it leaves a prim.
    let up = ref layer.prims[layer.prims[variant].children[0]].property("up")!.targets
    Swag.require(up.explicit[0] == "/A/B/X" and up.explicit[1] == "/A/B/X" and up.explicit[2] == "/A/B/S.p")
}

// List edits replace one another by kind, and an explicit list replaces them all.
#test
{
    let layer = expect read("""

        def "A" (
        references = @a@
        prepend references = @b@
        append references = [@c@, @d@</P>]
        prepend clipSets = ["a"]
        append clipSets = ["b"]
        ) {
        prepend rel r = </X>
        rel r = [</Y>]
        }

        """)
    let prim  = ref layer.prims[1]
    Swag.require(not prim.references.isExplicit and prim.references.explicit.isEmpty())
    Swag.require(prim.references.prepended.count == 1 and prim.references.appended[1].primPath == "/P")
    Swag.require(prim.field("clipSets")!.entries.count == 2)
    Swag.require(prim.properties[0].targets.isExplicit and prim.properties[0].targets.prepended.isEmpty())
}

// Many names in one prim go through a table.
#test
{
    var body = String.from("def \"A\" {\n")
    for index in 2000
    {
        body.appendFormat("int p% = %\nint p%.timeSamples = { 0: 1 }\ndef \"c%\" {}\n", index, index, index, index)
    }

    body += "}\n"
    let layer = expect read(body)
    Swag.require(layer.prims[1].properties.count == 2000 and layer.prims[1].children.count == 2000)
    Swag.require(attribute(layer, "/A", "p1234").value.number(0) == 1234)
    Swag.require(attribute(layer, "/A", "p1234").samples.times.count == 1)
}

// Invalid documents fail with their line and the element at fault.
#test
{
    let failures: [?] struct {body, message: string} = [
        {"def \"A\" {\nint a = x }",                               "line 3: a number is expected"},
        {"def \"A\" { int a = 3000000000 }",                       "3000000000 is out of range"},
        {"def \"A\" { uchar a = -1 }",                             "out of range"},
        {"def \"A\" { float3 a = (1, 2) }",                        "',' is missing in a tuple"},
        {"def \"A\" { int[] a = [,] }",                            "a number is expected"},
        {"def \"A\" { string a = \"b\nc\" }",                      "no closing quote"},
        {"def \"A\" { asset a = @b\n@ }",                          "no closing '@'"},
        {"def \"A\" { rel r = </a//b> }",                          "</a//b> is not valid"},
        {"def \"A\" { rel r = <../..> }",                          "is not valid"},
        {"def \"A\" { def \"B\" {} def \"B\" {} }",                "\"B\" is defined twice under /A"},
        {"def \"1A\" {}",                                          "\"1A\" is not a valid prim name"},
        {"def \"A\" { float a; double a = 1 }",                    "already has another type"},
        {"def \"A\" { opaque a = 1 }",                             "opaque takes no value"},
        {"def \"A\" { float a.other = 1 }",                        "unknown field \"other\""},
        {"def \"A\" { add float a = 1 }",                          "list edit"},
        {"def \"A\" { float a.timeSamples = { nan: 1 } }",         "not finite"},
        {"def \"A\" ( references = @a@<B> ) {}",                   "not an absolute prim path"},
        {"def \"A\" ( customData = { foo a = 1 } ) {}",            "unknown type foo"},
        {"def \"A\" { variantSet \"v\" = { \"a\" {} \"a\" {} } }", "\"a\" of \"v\" is defined twice"},
        {"def \"A\" {",                                            "a type name is expected"},
        {"/* comment",                                             "a comment has no end"},
        {"float a = 1",                                            "a prim is expected"}]
    for failure in failures
    {
        let message = readFailure(failure.body)
        Swag.require(message.startsWith("USD") and message.contains(failure.message), failure.message)
    }

    Swag.require(not Usd.isText("PXR-USDC") and Usd.isText("#usda 1.0"))
    discard catch Usd.readText("#usda 2.0\n", "") as e
    {
        Swag.require(e is Errors.UnsupportedFormatError)
    }
}

// A list edit of a field that is not a list is refused, whatever the field already holds.
#test
{
    let bodies: [?] string = [
        "def \"A\" ( kind = \"x\"\nadd kind = \"y\" ) {}",
        "def \"A\" ( add kind = \"x\"\nadd kind = \"y\" ) {}",
        "def \"A\" ( prepend kind = \"x\" ) {}",
        "def \"A\" ( customData = {}\nadd customData = {} ) {}",
        "def \"A\" ( customData = { int a = 1 }\nadd customData = {} ) {}",
        "def \"A\" ( \"note\"\nadd comment = \"y\" ) {}",
        "def \"A\" { int a = 1 ( doc = \"x\"\ndelete doc = \"y\" ) }",
        "def \"A\" ( add variants = {} ) {}",
        "def \"A\" ( add relocates = {} ) {}",
        "( add relocates = {} )",
        "( add defaultPrim = \"A\" )"]
    for body in bodies
    {
        let message = readFailure(body)
        Swag.require(message.startsWith("USD") and message.contains("does not accept a list edit"), body)
    }

    // A list keeps the edits of several statements.
    let layer = expect read("def \"A\" ( add clipSets = [\"a\"]\ndelete clipSets = [\"b\"]\nadd other = [c]\ndelete other = [d] ) {}")
    let prim  = ref layer.prims[layer.findPrim("/A")]
    Swag.require(prim.field("clipSets")!.entries.count == 2 and prim.field("other")!.entries.count == 2)
}

// The limits bound the prims, the properties, the values and the nesting.
#test
{
    func failure(body: string, limits: Usd.ReadLimits)->String
    {
        discard catch Usd.readText(String.join("#usda 1.0\n", body).toSlice(), "", limits) as e
        {
            Swag.require(e is Errors.OverflowError)
            return Errors.message(e)
        }

        return {}
    }

    let body = "def \"A\" ( customData = { dictionary a = { dictionary b = { int[] c = [1, 2, 3] } } } ) { int a; int b; def \"B\" { def \"C\" {} } }"
    Swag.require(failure(body, {}).isEmpty())
    Swag.require(failure(body, {maxPrims: 3}).contains("3 prims"))
    Swag.require(failure(body, {maxProperties: 1}).contains("1 properties"))
    Swag.require(failure(body, {maxDepth: 2}).contains("2 levels"))
    Swag.require(failure(body, {maxValueBytes: 11}).contains("more values"))

    // Deep nesting stops at the default limit instead of the end of the stack.
    var deep = String.from("def \"A\" ( customData = ")
    for _ in 100_000
    {
        deep += "{ dictionary a = "
    }

    Swag.require(failure(deep, {}).contains("levels"))
}

// The writer refuses what has no text form.
#test
{
    func failure(layer: Usd.Layer)->String
    {
        discard catch Usd.writeText(layer) as e
        {
            return Errors.message(e)
        }

        return {}
    }

    var named = Usd.Layer.create()
    discard named.addPrim(0, "a b", "")
    Swag.require(failure(named).contains("valid name"))

    var cyclic = Usd.Layer.create()
    let prim   = cyclic.addPrim(0, "A", "")
    cyclic.prims[prim].children.add(prim)
    Swag.require(failure(cyclic).contains("several places"))

    var mismatched = Usd.Layer.create()
    let owner      = mismatched.addPrim(0, "A", "")
    mismatched.prims[owner].addAttribute("a", "float3", Usd.Value.ofToken("x"))
    Swag.require(failure(mismatched).contains("declared type"))

    // A spline read from a crate is binary.
    var curve  = Usd.Layer.create()
    let owned  = curve.addPrim(0, "A", "")
    var spline = Usd.Property{name: "speed", typeName: "double"}
    spline.metadata.add(Usd.Field{"spline", Usd.Value{type: .Spline}})
    curve.prims[owned].properties.add(spline)
    Swag.require(failure(curve).contains("\"speed\" has a spline"))

    var target = Usd.Layer.create()
    let holder = target.addPrim(0, "A", "")
    var relation: Usd.Property
    relation.name = "r"
    relation.isRelationship     = true
    relation.targets.isExplicit = true
    relation.targets.explicit.add("/A>\n")
    target.prims[holder].properties.add(relation)
    Swag.require(failure(target).contains("cannot be written"))
}

// Damaged documents fail or read as a layer the writer and the reader agree on.
#test
{
    func survive(bytes: [..] const u8)
    {
        let layer = catch Usd.readText(bytes, "fuzz.usda")
        {
            return
        }

        let text = catch Usd.writeText(layer)
        {
            return
        }

        let again = expect Usd.readText(text.toSlice(), "fuzz.usda")
        Swag.require((expect Usd.writeText(again)) == text)
    }

    let source = fixture("constructs.usda")
    for length in source.count
    {
        survive(source.toSlice()[until length])
    }

    const Replacements = "\0\"'()[]{}<>@#/=.,;:-\\ \n09aeZ\u00FF"
    var seed = 0x2545F491_u32
    for _ in 20_000
    {
        var damaged = source
        for _ in 1 + seed % 3
        {
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            damaged[(seed >> 8) % damaged.count] = Replacements[seed % Replacements.count]
        }

        survive(damaged.toSlice())
    }
}
