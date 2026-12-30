#global #[Swag.StrictSafety]
#global namespace Blender

using Core

private const MaxMaterialSlots = 32767_u64

// Resolves the object's material table over the mesh's slots. Blender uses one bit per slot
// to distinguish an object binding from a binding shared by every object that uses the mesh.
func meshMaterials(document: *const Document, mesh, object: Record)->Array!{u64} fail
{
    let count = try document.numberIf(mesh, "totcol")
    if count > MaxMaterialSlots
    {
        fail invalidError("Blender mesh has an invalid material slot count")
    }

    var result: #returntype
    if not count
    {
        return result
    }

    let dataSlots       = try document.requireBlock(try document.pointerIf(mesh, "mat"), mesh.owner)
    let objectCount     = try document.numberIf(object, "totcol")
    let overrideAddress = try document.pointerIf(object, "matbits")
    var overrides:       Block
    var objectMaterials: Block
    if overrideAddress
    {
        overrides = try document.requireBlock(overrideAddress, object.owner)
        if objectCount > MaxMaterialSlots or objectCount > overrides.size
        {
            fail invalidError("Blender object material flags are truncated")
        }

        let address = try document.pointerIf(object, "mat")
        if address
        {
            objectMaterials = try document.requireBlock(address, object.owner)
        }
    }

    result.reserve(count)
    for slot in count
    {
        let local = overrides.offset and
                    slot < objectCount and
                    document.reader.bytes[overrides.offset + slot] != 0
        if local
        {
            result.add(objectMaterials.offset ? try document.pointerArrayEntry(objectMaterials, slot) : 0)
        }
        else
        {
            result.add(try document.pointerArrayEntry(dataSlots, slot))
        }
    }

    return result
}

// A Prism primitive has one material. Duplicate only vertices referenced by more than one
// slot, preserving attributes and triangle winding in each resulting primitive.
func partitionMaterials(source: *const Primitive, slots: [..] const u32, slotCount, vertexBudget: u64)->Array!{Primitive} fail
{
    var result: #returntype
    result.resize(slotCount)
    var remaps: Array!{HashTable!{u32, u32}}
    remaps.resize(slotCount)
    var vertices = 0_u64
    for slot, triangle in slots
    {
        let target = ref result[slot]
        let remap  = ref remaps[slot]
        if target.targets.isEmpty() and source.targets.count
        {
            target.targets.resize(source.targets.count)
        }

        if target.influences.isEmpty() and source.influences.count
        {
            target.influences.resize(source.influences.count)
        }

        for corner in 3_u32
        {
            let original = source.indices[triangle * 3 + corner]
            if let last = remap.tryFind(original)
            {
                target.indices.add(last.value)
                continue
            }

            if vertices >= vertexBudget
            {
                fail limitError("Blender material binding exceeds the output vertex limit")
            }

            let index = cast(u32, target.positions.count)
            remap.add(original, index)
            target.indices.add(index)
            target.positions.add(source.positions[original])
            target.normals.add(source.normals[original])
            if target.texCoordSets.isEmpty()
            {
                target.texCoordSets.resize(source.texCoordSets.count)
            }

            for ref set, index in target.texCoordSets
            {
                set.add(source.texCoordSets[index][original])
            }

            if source.colors.count
            {
                target.colors.add(source.colors[original])
            }

            for ref set, index in target.influences
            {
                let influences = ref source.influences[index]
                set.weights.add(influences.weights[original])
                let start = cast(u64, original) * 4
                set.joints.add(influences.joints.toSlice()[start until start + 4])
            }

            for ref morph, index in target.targets
            {
                morph.positions.add(source.targets[index].positions[original])
            }

            vertices += 1
        }

        if triangle % 4096 == 0
        {
            try checkImportCancellation("Blender")
        }
    }

    return result
}
