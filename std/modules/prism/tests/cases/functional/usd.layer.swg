#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Paths name prims both ways, through variants, and numbers read back from their packed bytes.
#test
{
    var layer = Usd.Layer.create("test.usda")
    let world = layer.addPrim(0, "World", "Xform")
    let mesh  = layer.addPrim(world, "Body", "Mesh")
    Swag.require(layer.pathOf(mesh) == "/World/Body")
    Swag.require(layer.findPrim("/World/Body") == mesh and layer.findPrim("/") == 0)
    Swag.require(layer.findPrim("/World/Missing") == Usd.NoPrim and layer.findPrim("") == Usd.NoPrim)

    // The content of a variant is a prim that no list of children names.
    let content = cast(u32, layer.prims.count)
    layer.prims.add(Usd.Prim{parent: mesh})
    var set: Usd.VariantSet
    set.name = "look"
    set.variants.add(Usd.Variant{"red", content})
    layer.prims[mesh].variantSets.add(#move set)
    let inner = layer.addPrim(content, "Paint", "Material")
    Swag.require(layer.pathOf(inner) == "/World/Body{look=red}Paint")

    let points: [2] Vector3 = [{1, 2, 3}, {4, 5, 6}]
    layer.prims[mesh].addAttribute("points", "point3f[]", Usd.Value.ofElements!{Vector3}(.Vec3f, points, true))
    let value = ref layer.prims[mesh].property("points")!.value
    Swag.require(value.count() == 2 and value.number(4) == 5 and value.floats().count == 6)

    let halves: [3] u16 = [0x3C00, 0xC000, 0x0001]
    let packed = Usd.Value.ofElements!{u16}(.Half, halves, true)
    Swag.require(packed.number(0) == 1 and packed.number(1) == -2 and packed.number(2) == 1.0 / 16777216.0)
}
