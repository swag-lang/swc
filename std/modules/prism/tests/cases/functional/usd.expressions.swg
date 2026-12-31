#global #[Swag.StrictSafety]
#global private

using Core

// Holds the layers that the scenes below refer to: two leaves, and a middle layer that chooses
// one of them.
struct LayerSource {}

impl Usd.IAssetSource for LayerSource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        var text: string
        switch path
        {
        case "red.usda":  text = "#usda 1.0\ndef \"M\" {\n int red = 1\n}\n"
        case "blue.usda": text = "#usda 1.0\ndef \"M\" {\n int blue = 1\n}\n"
        case "mid.usda":  text = """
            #usda 1.0
            (
            expressionVariables = {
            string C = "blue"
            }
            )
            def "M" (
            references = @`"${C}.usda"`@</M>
            ) {
            asset file = @`"${C}.png"`@
            asset[] files = [@`"./${C}.png"`@, @plain.png@]
            }

            """
        default:          fail Errors.FileNotFoundError{"no such file"}
        }

        var result: #returntype
        result.add(cast([..] const u8, text))
        return result
    }
}

// Composes a root layer with the expression variables `variables`.
func composeText(variables, content: string, head = "")->Usd.Composition
{
    let text  = Format.toString("#usda 1.0\n(\n expressionVariables = {\n%\n}\n%\n)\n%", variables, head, content)
    let layer = expect Usd.readLayer(cast([..] const u8, text.toString()), "root.usda")
    var source: LayerSource
    return expect Usd.compose(layer, ref source)
}

func hasProperty(stage: Usd.Composition, path, name: string)->bool
{
    let index = stage.layer.findPrim(path)
    return index != Usd.NoPrim and stage.layer.prims[index].property(name) != null
}

func variableOf(name: string, value: string)->Usd.DictionaryEntry
{
    return {name, "string", Usd.Value.ofString(.String, value)}
}

// Returns what an expression gives, and "error" when it is not valid.
func evaluate(text: string)->String
{
    var variables: Array!{Usd.DictionaryEntry}
    variables.add(variableOf("A", "x"))
    variables.add(variableOf("B", "`\"${A}y\"`"))
    variables.add(variableOf("R", "`\"${R}\"`"))
    variables.add(variableOf("BAD", "`foo(`"))
    let isOn: [1] u8 = [1]
    variables.add({"T", "bool", Usd.Value.ofElements!{u8}(.Bool, isOn, false)})
    let three: [1] s32 = [3]
    variables.add({"I", "int", Usd.Value.ofElements!{s32}(.Int, three, false)})
    var list = Usd.Value{type: .String, isArray: true}
    list.strings.add("a")
    list.strings.add("x")
    variables.add({"L", "string[]", list})

    var work = 0_u64
    return catch Usd.evaluateExpression(Format.toString("`%`", text), variables.toSlice(), ref work) as error
    {
        discard error
        return String.from("error")
    }
}

// The functions and the literals, with the results of OpenUSD 26.11.
#test
{
    let expected: [48] [2] string = [
        ["\"a${A}b\"", "axb"],
        ["'a${B}b'", "axyb"],
        ["${A}", "x"],
        ["\"a${MISSING}b\"", "a${MISSING}b"],
        ["${MISSING}", "error"],
        ["${MISSING:\"q\"}", "q"],
        ["${A:\"q\"}", "x"],
        ["\"a${MISSING:'q'}b\"", "aqb"],
        ["${MISSING:${A}}", "error"],
        ["\"a${MISSING:\"${A}\"}b\"", "error"],
        ["\"\\$A\"", "$A"],
        ["\"$${A}\"", "$x"],
        ["\"a${I}\"", "error"],
        ["None", ""],
        ["3", "error"],
        ["${R}", "error"],
        ["${BAD}", "error"],
        ["if(${T}, \"yes\", \"no\")", "yes"],
        ["if(not(${T}), \"yes\")", ""],
        ["if(true, \"a\", ${BAD})", "a"],
        ["if(true, \"a\", 1)", "error"],
        ["if(true, \"a\", None)", "a"],
        ["if(eq(${I}, 3), \"yes\", \"no\")", "yes"],
        ["if(eq(${I}, \"3\"), \"yes\", \"no\")", "error"],
        ["if(neq(${A}, \"x\"), \"yes\", \"no\")", "no"],
        ["if(and(lt(1, 2), leq(2, 2), gt(\"b\", \"a\"), geq(-1, -1)), \"yes\", \"no\")", "yes"],
        ["if(or(false, true, ${BAD}), \"yes\", \"no\")", "yes"],
        ["if(and(None, true), \"yes\", \"no\")", "error"],
        ["if(lt(None, None), \"yes\", \"no\")", "error"],
        ["if(defined(\"A\", \"B\"), \"yes\", \"no\")", "yes"],
        ["if(defined(\"A\", \"Z\"), \"yes\", \"no\")", "no"],
        ["if(contains(${L}, ${A}), \"yes\", \"no\")", "yes"],
        ["if(contains(\"abc\", \"bc\"), \"yes\", \"no\")", "yes"],
        ["if(contains([1, 2], \"a\"), \"yes\", \"no\")", "error"],
        ["at(${L}, 0)", "a"],
        ["at([\"p\", \"q\"], -1)", "q"],
        ["at(\"pq\", 1)", "q"],
        ["at(${L}, 2)", "error"],
        ["if(eq(len(${L}), 2), \"yes\", \"no\")", "yes"],
        ["if(eq(len( \"abc\" ), 3), \"yes\", \"no\")", "yes"],
        ["if(eq(-9223372036854775808, 9223372036854775807), \"yes\", \"no\")", "no"],
        ["if(eq(9223372036854775808, 1), \"yes\", \"no\")", "error"],
        ["foo(1)", "error"],
        ["If(true, \"a\")", "error"],
        ["\"a\" ", "error"],
        ["\"a", "error"],
        ["[1,]", "error"],
        ["if(true, \"a\"", "error"]]
    for pair in expected
    {
        Swag.require(evaluate(pair[0]) == pair[1])
    }
}

// Expressions choose references, payloads, sublayers, variants and assets.
#test
{
    let content = """

        def "Ref" (
        references = @`"${C}.usda"`@</M>
        ) {
        asset file = @`"./${C}.png"`@
        }
        def "Load" (
        payload = @`if(eq(${C}, "red"), "blue.usda")`@</M>
        ) {
        }
        def "None" (
        references = @`if(eq(${C}, "blue"), "blue.usda")`@</M>
        ) {
        }
        def "Pick" (
        variants = { string v = "`${C}`" }
        prepend variantSets = "v"
        ) {
        variantSet "v" = {
        "red" {
        int chosen = 1
        }
        "blue" {
        int other = 1
        }
        }
        }

        """
    let stage   = composeText("string C = \"red\"", content, "subLayers = [@`\"${C}.usda\"`@, @`None`@]")
    Swag.require(hasProperty(stage, "/M", "red"))
    Swag.require(hasProperty(stage, "/Ref", "red"))
    Swag.require(hasProperty(stage, "/Load", "blue"))
    Swag.require(stage.layer.findPrim("/None") != Usd.NoPrim)
    Swag.require(hasProperty(stage, "/Pick", "chosen"))
    Swag.require(not hasProperty(stage, "/Pick", "other"))
    let file = stage.layer.prims[stage.layer.findPrim("/Ref")].property("file")
    Swag.require(file!.value.text() == "red.png")
}

// The variables of a layer reach the ones it refers to, and win over theirs. The same layer gives
// two contents to two layers with other variables.
#test
{
    let content = "def \"A\" (references = @mid.usda@</M>) {}\n"
    let own     = composeText("", content)
    Swag.require(own.missing.isEmpty())
    Swag.require(hasProperty(own, "/A", "blue"))
    Swag.require(own.layer.prims[own.layer.findPrim("/A")].property("file")!.value.text() == "blue.png")

    let outer = composeText("string C = \"red\"", content)
    Swag.require(outer.missing.isEmpty())
    Swag.require(hasProperty(outer, "/A", "red"))
    Swag.require(not hasProperty(outer, "/A", "blue"))
    let files = ref outer.layer.prims[outer.layer.findPrim("/A")].property("files")!.value.strings
    Swag.require(files.count == 2 and files[0] == "red.png" and files[1] == "plain.png")
}

// An expression that is not valid leaves its arc out and is named. The next opinion about a variant
// counts instead.
#test
{
    let content = """

        def "A" (
        references = [@`foo(1)`@, @blue.usda@</M>]
        ) {
        }
        def "B" (
        variants = { string v = "`${MISSING}`" }
        references = </Base>
        ) {
        }
        def "Base" (
        variants = { string v = "a" }
        prepend variantSets = "v"
        ) {
        variantSet "v" = {
        "a" {
        int chosen = 1
        }
        }
        }

        """
    let stage   = composeText("", content)
    Swag.require(hasProperty(stage, "/A", "blue"))
    Swag.require(hasProperty(stage, "/B", "chosen"))
    var named = 0_u64
    for ref message in stage.missing
    {
        named += Utf8.contains((deref message).toString(), "foo") or Utf8.contains((deref message).toString(), "MISSING") ? 1 : 0
    }

    Swag.require(named == 2)
}

// Variables that repeat each other, or themselves, and deep expressions end.
#test
{
    var variables: String
    variables += "string V0 = \"xxxxxxxx\"\n"
    for level in 60
    {
        variables += Format.toString("string V% = '`\"${V%}${V%}\"`'\n", level + 1, level, level)
    }

    variables += "string P = \"`${Q}`\"\nstring Q = \"`${P}`\"\n"
    var deep: String
    for _ in 100000
    {
        deep += "not("
    }

    var content: String
    for index in 200
    {
        content += Format.toString("def \"A%\" (references = @`\"${V60}%\"`@) {}\n", index, index)
    }

    content += "def \"P\" (references = @`${P}`@) {}\n"
    content += Format.toString("def \"D\" (references = @`%`@) {}\n", deep)
    let stage = composeText(variables, content)
    Swag.require(stage.layer.prims.count == 203)
    Swag.require(not stage.missing.isEmpty())
}
