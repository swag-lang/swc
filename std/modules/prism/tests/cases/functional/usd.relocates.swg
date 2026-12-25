#global private

using Core

// Holds only `model.usda`, which every scene below refers to.
struct ModelSource {}

impl Usd.IAssetSource for ModelSource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        if path != "model.usda"
        {
            fail Errors.FileNotFoundError{"no such file"}
        }

        let model = """

            def "M" {
            rel targets = [</M/Arm/Hand>, </M/Arm>]
            def "Arm" (inherits = </M/Style>) {
            int a = 1
            def "Hand" {
            int h = 2
            rel up = </M/Arm>
            }
            }
            def "Base" {
            int b = 3
            }
            class "Style" {
            int style = 4
            def "Ring" {
            }
            }
            }

            """
        var result: #returntype
        result.add(cast([..] const u8, "#usda 1.0\n"))
        result.add(cast([..] const u8, model))
        return result
    }
}

// Composes a root layer that can refer to the model.
func composeText(content: string, limits: Usd.ReadLimits = {})->Usd.Composition fail
{
    let text  = Format.toString("#usda 1.0\n%", content)
    let layer = expect Usd.readLayer(cast([..] const u8, text.toString()), "root.usda")
    var source: ModelSource
    return try Usd.compose(layer, ref source, limits)
}

// Composes the model at `/P` with the relocates `pairs`.
func relocate(pairs: string, content = "")->Usd.Composition
{
    return expect composeText(Format.toString("(\n relocates = { % }\n)\ndef \"P\" (references = @model.usda@</M>) {\n%\n}\n", pairs, content))
}

// Returns the names of the children of `path`, "-" when the prim is not there.
func childrenOf(stage: Usd.Composition, path: string)->String
{
    let index = stage.layer.findPrim(path)
    if index == Usd.NoPrim
    {
        return String.from("-")
    }

    var result: #returntype
    for child in stage.layer.prims[index].children
    {
        result += Format.toString(result.isEmpty() ? "%" : " %", stage.layer.prims[child].name)
    }

    return result
}

func valueOf(stage: Usd.Composition, path, name: string)->f64
{
    let index = stage.layer.findPrim(path)
    Swag.require(index != Usd.NoPrim)
    let property = stage.layer.prims[index].property(name)
    return property ? property.value.number(0) : -1
}

func targetsOf(stage: Usd.Composition, path, name: string)->String
{
    var result: #returntype
    for ref target in stage.layer.prims[stage.layer.findPrim(path)].property(name)!.targets.explicit
    {
        result += Format.toString(result.isEmpty() ? "%" : " %", target)
    }

    return result
}

// A prim renamed in place keeps its rank, its content, and the targets that lead to it.
#test
{
    let stage = relocate("</P/Arm>: </P/Limb>", "over \"Limb\" {\n int a = 9\n}\n")
    Swag.require(stage.missing.isEmpty())
    Swag.require(childrenOf(stage, "/P") == "Limb Base")
    Swag.require(childrenOf(stage, "/P/Limb") == "Hand Ring" or childrenOf(stage, "/P/Limb") == "Ring Hand")
    Swag.require(valueOf(stage, "/P/Limb", "a") == 9)
    Swag.require(valueOf(stage, "/P/Limb", "style") == 4)
    Swag.require(targetsOf(stage, "/P", "targets") == "/P/Limb/Hand /P/Limb")
    Swag.require(targetsOf(stage, "/P/Limb/Hand", "up") == "/P/Limb")
}

// A prim that moves under another one comes last. A second move starts where the first one ends.
#test
{
    let stage = relocate("</P/Arm>: </P/Limb>, </P/Limb/Hand>: </P/Base/Hand>")
    Swag.require(stage.missing.isEmpty())
    Swag.require(childrenOf(stage, "/P") == "Limb Base")
    Swag.require(childrenOf(stage, "/P/Limb") == "Ring")
    Swag.require(childrenOf(stage, "/P/Base") == "Hand")
    Swag.require(valueOf(stage, "/P/Base/Hand", "h") == 2)
    Swag.require(targetsOf(stage, "/P", "targets") == "/P/Base/Hand /P/Limb")
}

// An empty target removes the source.
#test
{
    let stage = relocate("</P/Arm>: <>")
    Swag.require(stage.missing.isEmpty())
    Swag.require(childrenOf(stage, "/P") == "Base")
}

// Nothing stays at the source: what is authored there is left out, and no arc leads to it.
#test
{
    let stage = expect composeText("""

        (
        relocates = { </P/Arm>: </P/Limb> }
        )
        def "P" (references = @model.usda@</M>) {
        over "Arm" {
        int a = 7
        }
        }
        def "ToSource" (references = </P/Arm>) {
        }
        def "ToTarget" (references = </P/Limb>) {
        }
        def "ToParent" (references = </P>) {
        }

        """)
    Swag.require(stage.missing.count == 2)
    Swag.require(childrenOf(stage, "/P") == "Limb Base")
    Swag.require(valueOf(stage, "/P/Limb", "a") == 1)
    Swag.require(valueOf(stage, "/ToSource", "a") == -1)
    Swag.require(valueOf(stage, "/ToTarget", "a") == 1)
    Swag.require(childrenOf(stage, "/ToParent") == "Limb Base")
}

// Relocates that contradict each other, or that make no sense, are all left out and named.
#test
{
    for pairs in ["</P>: </Q>",
                  "</P/Arm>: </P/Arm/Hand>",
                  "</P/Arm/Hand>: </P/Arm>",
                  "</P/Arm>: </P/B1>, </P/B1>: </P/C1>",
                  "</P/Arm>: </P/T>, </P/Base>: </P/T>",
                  "</P/Arm>: </P/Base>, </P/Base>: </P/Arm>",
                  "</P/Arm>: <>, </P/Arm/Hand>: <>"]
    {
        let stage = relocate(pairs)
        Swag.require(not stage.missing.isEmpty())
        Swag.require(stage.layer.findPrim("/P/Base") != Usd.NoPrim)
        Swag.require(stage.layer.findPrim("/P/B1") == Usd.NoPrim)
        Swag.require(stage.layer.findPrim("/P/T") == Usd.NoPrim)
    }
}

// Many relocates, long chains and moves that feed themselves stay bounded.
#test
{
    var wide:  String
    var chain: String
    var refs:  String
    for index in 600
    {
        wide  += Format.toString("</P/A%>: </P/B%>,\n", index, index)
        chain += Format.toString("</P/T%/N>: </P/T%>,\n", index, index + 1)
        refs  += Format.toString("def \"R%\" (references = </P>) {}\n", index)
    }

    let limits = Usd.ReadLimits{maxPrims: 20000}
    for pairs in [wide.toString(), chain.toString()]
    {
        let content = Format.toString("(\n relocates = {\n%}\n)\ndef \"P\" (references = @model.usda@</M>) {}\n%", pairs, refs)
        var error: Swag.Error
        let stage   = catch composeText(content, limits) into error orelse {}
        Swag.require(error.value() or stage.layer.prims.count <= 20000)
    }

    // The source is inside what moves to its target.
    let content = """

        (
        relocates = { </A/X>: </B/Y>, </B/Z>: </A/W> }
        )
        def "A" (inherits = </B>) {
        }
        def "B" (inherits = </A>) {
        def "Z" {
        }
        }

        """
    discard catch composeText(content, limits)
}
