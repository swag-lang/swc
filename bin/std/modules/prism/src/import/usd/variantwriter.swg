#global namespace Usd

using Core

// Variant set of the default prim that holds the material variants, and the variant it selects:
// the look of the scene without a variant.
private const VariantSetName     = "materials"
private const DefaultVariantName = "default"

// A `Mesh` prim whose material depends on the variant.
struct VaryingMesh
{
    prim:     u32
    material: u32     // Without a variant.
    variants: Array!{VariantMaterial}
}

// Writes the material variants of the scene.
//
// One set on the default prim switches the whole scene. A binding on the mesh itself would be
// stronger than those of the variants, so each variant gives every varying mesh its material, and
// so does the default one.
impl SceneWriter
{
    // Binds the mesh `prim` to the material of `primitive`, or leaves it to `writeVariants`.
    mtd bindMaterial(prim: u32, primitive: Primitive)
    {
        if primitive.variants.isEmpty()
        {
            .authorLook(prim, primitive.material)
        }
        else
        {
            .varying.add(VaryingMesh{prim, primitive.material, primitive.variants})
        }

        if primitive.material != NoMaterial or not primitive.variants.isEmpty()
        {
            .layer.prims[prim].applySchema("MaterialBindingAPI")
        }
    }

    // Writes the set, once every mesh has its prim.
    mtd writeVariants() fail
    {
        if .varying.isEmpty()
        {
            return
        }

        var set:   VariantSet
        var names: Array!{DictionaryEntry}
        set.name = VariantSetName
        set.variants.add(try .writeVariant(DefaultVariantName, null))
        for ref name, index in .scene.variants
        {
            let variant = cast(u32, index)
            let written = try .writeVariant(deref name, ref variant)
            if written.name != name
            {
                names.add(DictionaryEntry{written.name, "string", Value.ofString(.String, deref name)})
            }

            set.variants.add(written)
        }

        let root = ref .layer.prims[.root]
        root.variantSets.add(set)
        root.variantSetNames.prepended.add(VariantSetName)
        root.variantSelections.add(VariantSelection{VariantSetName, DefaultVariantName})
        if not names.isEmpty()
        {
            var fields: Value
            var owner:  Value
            var data:   Value
            fields.type    = .Dictionary
            fields.entries = #move names
            owner.type     = .Dictionary
            owner.entries.add(DictionaryEntry{VariantNamesField, "dictionary", fields})
            data.type = .Dictionary
            data.entries.add(DictionaryEntry{VariantNamesOwner, "dictionary", owner})
            root.metadata.add(Field{"customData", data})
        }
    }

    // Writes the content of the variant at `variant` in the scene, or of the default one.
    private mtd writeVariant(name: string, variant: maybe *const u32)->Variant fail
    {
        try checkExportCancellation()
        let content = cast(u32, .layer.prims.count)
        var prim    = Prim{specifier: .Over, parent: .root}
        .layer.prims.add(#move prim)

        var overs: HashTable!{u32, u32}     // Prims of the content by the prim of the layer they edit.
        overs.add(.root, content)
        for ref mesh in .varying
        {
            var chain: Array!{u32}
            var above = mesh.prim
            while not overs.contains(above)
            {
                chain.add(above)
                above = .layer.prims[above].parent
            }

            var over = overs[above]
            for source in chain.reversed()
            {
                over = .layer.addPrim(over, .layer.prims[source].name, "", .Over)
                overs.add(source, over)
            }

            var material = mesh.material
            for mapping in mesh.variants where variant and mapping.variant == deref variant
            {
                material = mapping.material
                break
            }

            .authorLook(over, material)
        }

        return Variant{.claimName("variants", name, "variant"), content}
    }

    // Writes on `index` what a mesh takes from the material `material`.
    private mtd authorLook(index, material: u32)
    {
        if material == NoMaterial
        {
            return
        }

        let prim = ref .layer.prims[index]
        if .scene.materials[material].doubleSided
        {
            prim.author("doubleSided", "bool", scalarValue!{bool}(.Bool, true)).uniform = true
        }

        prim.authorRelationship("material:binding", [.materialPaths[material]])
    }
}
