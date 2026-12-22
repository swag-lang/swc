#global private

using Core

// Holds only `model.usda`.
struct ModelSource
{
    text: string
}

impl Usd.IAssetSource for ModelSource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        if path != "model.usda"
        {
            fail Errors.FileNotFoundError{"no such file"}
        }

        var result: #returntype
        result.add(cast([..] const u8, "#usda 1.0\n"))
        result.add(cast([..] const u8, .text))
        return result
    }
}

// Returns the sites that make the prim at `path`, strongest first: each one puts its name in front
// of the schemas of the weaker ones. The expected orders come from OpenUSD 26.11.
func orderOf(root, model, path: string)->String
{
    let text   = Format.toString("#usda 1.0\n%", root)
    let layer  = expect Usd.readLayer(cast([..] const u8, text.toString()), "root.usda")
    var source = ModelSource{model}
    let stage  = expect Usd.compose(layer, ref source)
    Swag.require(stage.missing.isEmpty())
    let index = stage.layer.findPrim(path)
    Swag.require(index != Usd.NoPrim)
    var result: #returntype
    for ref name in stage.layer.prims[index].apiSchemas.explicit
    {
        result += Format.toString(result.isEmpty() ? "%" : " %", deref name)
    }

    return result
}

// A class of a referenced prim is looked for in the referencing layer too, right after the
// inheriting prim.
#test
{
    let root  = """
def "A" (
    prepend apiSchemas = ["rA"]
    references = @model.usda@</X>
) {
}
class "C" (
    prepend apiSchemas = ["rC"]
) {
}
"""
    let model = """
def "X" (
    prepend apiSchemas = ["mX"]
    inherits = </C>
) {
}
class "C" (
    prepend apiSchemas = ["mC"]
) {
}
"""
    Swag.require(orderOf(root, model, "/A") == "rA rC mX mC")
}

// What a referenced prim specializes is weaker than the reference, and stronger in the outer
// layer.
#test
{
    let root  = """
def "A" (
    prepend apiSchemas = ["rA"]
    references = @model.usda@</X>
) {
}
class "S" (
    prepend apiSchemas = ["rS"]
) {
}
"""
    let model = """
def "X" (
    prepend apiSchemas = ["mX"]
    specializes = </S>
) {
}
class "S" (
    prepend apiSchemas = ["mS"]
) {
}
"""
    Swag.require(orderOf(root, model, "/A") == "rA mX rS mS")
}

// A specialized prim is weaker than every other arc of the prim.
#test
{
    let root  = """
def "A" (
    prepend apiSchemas = ["rA"]
    specializes = </S>
    references = @model.usda@</X>
    inherits = </C>
) {
}
class "S" (
    prepend apiSchemas = ["rS"]
) {
}
class "C" (
    prepend apiSchemas = ["rC"]
) {
}
"""
    let model = """
def "X" (
    prepend apiSchemas = ["mX"]
) {
}
"""
    Swag.require(orderOf(root, model, "/A") == "rA rC mX rS")
}

// What an inherited class specializes comes before what the prim itself does. What a specialized
// prim inherits stays with it.
#test
{
    let root  = """
def "A" (
    prepend apiSchemas = ["rA"]
    inherits = </B>
    specializes = </S>
) {
}
class "B" (
    prepend apiSchemas = ["rB"]
    specializes = </T>
) {
}
class "S" (
    prepend apiSchemas = ["rS"]
    inherits = </D>
    specializes = </U>
) {
}
class "T" (
    prepend apiSchemas = ["rT"]
) {
}
class "D" (
    prepend apiSchemas = ["rD"]
) {
}
class "U" (
    prepend apiSchemas = ["rU"]
) {
}
"""
    let model = """

"""
    Swag.require(orderOf(root, model, "/A") == "rA rB rT rS rD rU")
}

// A specialized prim that several ones lead to comes after all of them.
#test
{
    let root  = """
def "A" (
    prepend apiSchemas = ["rA"]
    references = @model.usda@</X>
    specializes = </S>
) {
}
class "S" (
    prepend apiSchemas = ["rS"]
) {
}
class "T" (
    prepend apiSchemas = ["rT"]
) {
}
"""
    let model = """
def "X" (
    prepend apiSchemas = ["mX"]
    specializes = </T>
) {
}
class "T" (
    prepend apiSchemas = ["mT"]
    specializes = </S>
) {
}
class "S" (
    prepend apiSchemas = ["mS"]
) {
}
"""
    Swag.require(orderOf(root, model, "/A") == "rA mX rT mT mS rS")
}

// The classes of a prim and those of its parent, seen from a child: its own specialized prims come
// first.
#test
{
    let root  = """
def "A" (
    prepend apiSchemas = ["rAK"]
    references = @model.usda@</X>
) {
    over "K" (
        prepend apiSchemas = ["rK"]
    ) {
    }
}
class "C" (
    prepend apiSchemas = ["rC"]
) {
    over "K" (
        prepend apiSchemas = ["rCK"]
    ) {
    }
}
class "S" (
    prepend apiSchemas = ["rS"]
) {
    over "K" (
        prepend apiSchemas = ["rSK"]
    ) {
    }
}
"""
    let model = """
def "X" (
    prepend apiSchemas = ["mX"]
    inherits = </C>
    specializes = </S>
) {
    def "K" (
        prepend apiSchemas = ["mXK"]
        specializes = </L>
    ) {
    }
}
class "C" (
    prepend apiSchemas = ["mC"]
) {
    over "K" (
        prepend apiSchemas = ["mCK"]
    ) {
    }
}
class "S" (
    prepend apiSchemas = ["mS"]
) {
    over "K" (
        prepend apiSchemas = ["mSK"]
    ) {
    }
}
class "L" (
    prepend apiSchemas = ["mL"]
) {
}
"""
    Swag.require(orderOf(root, model, "/A/K") == "rK rCK mXK mCK mL rSK mSK")
}

// The same with a specialized prim that specializes another one below its root.
#test
{
    let root  = """
def "A" (
    prepend apiSchemas = ["rA"]
    specializes = </S>
) {
    def "K" (
        prepend apiSchemas = ["rK"]
        specializes = </T>
    ) {
    }
}
class "S" (
    prepend apiSchemas = ["rS"]
) {
    over "K" (
        prepend apiSchemas = ["rSK"]
        specializes = </U>
    ) {
    }
}
class "T" (
    prepend apiSchemas = ["rT"]
) {
}
class "U" (
    prepend apiSchemas = ["rU"]
) {
}
"""
    let model = """

"""
    Swag.require(orderOf(root, model, "/A/K") == "rK rT rSK rU")
}

// Two classes that inherit the same one: it counts once, with the first of them.
#test
{
    let root  = """
def "A" (
    prepend apiSchemas = ["rA"]
    inherits = [</B>, </C>]
) {
}
class "B" (
    prepend apiSchemas = ["rB"]
    inherits = </D>
) {
}
class "C" (
    prepend apiSchemas = ["rC"]
    inherits = </D>
) {
}
class "D" (
    prepend apiSchemas = ["rD"]
) {
}
"""
    let model = """

"""
    Swag.require(orderOf(root, model, "/A") == "rA rB rD rC")
}
