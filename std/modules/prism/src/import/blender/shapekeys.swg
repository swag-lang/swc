#global namespace Blender

using Core, Core.Math, Core.Errors

const MaxMorphOffsets = 64_u64 * 1024 * 1024

private struct ShapeKey
{
    positions: u64
    relative:  u64
    weight:    f32
    masked:    bool
}

struct ShapeKeys
{
    basis:             AttributeData
    targetCount:       u64
    private keys:      Array!{ShapeKey}
    private baseIndex: u64
}

impl ShapeKeys
{
    func read(document: *const Document, mesh: Record, vertices: u64, scene: *Scene)->ShapeKeys fail
    {
        var result: ShapeKeys
        let address = try document.pointerIf(mesh, "key")
        if not address or not vertices
        {
            return result
        }

        let block = try document.requireBlock(address)
        if block.code == #run blockCode("ID")
        {
            scene.noteIgnored("Blender linked libraries")
            return result
        }

        let key = try document.record(block, "Key")
        if try document.numberIf(key, "type") != 1
        {
            scene.noteIgnored("Blender absolute shape keys")
            return result
        }

        if try document.numberIf(key, "elemsize") != 12
        {
            fail invalidError("Blender mesh shape key has an invalid element size")
        }

        let count  = try document.count(key, "totkey", "totkey")
        let refKey = try document.pointerIf(key, "refkey")
        var next   = try document.first(key, "block")
        if not count or count > document.blocks.count or not refKey
        {
            fail invalidError("Blender relative shape key list is invalid")
        }

        result.keys.reserve(count)
        for index in count
        {
            let item     = try document.record(try document.requireBlock(next, key.owner), "KeyBlock")
            let stored   = try document.count(item, "totelem", "totelem")
            let relative = try document.numberIf(item, "relative")
            let data     = try document.requireBlock(try document.pointerIf(item, "data"), item.owner)
            if stored != vertices or stored > data.size / 12 or relative >= count
            {
                fail invalidError("Blender relative shape key has invalid vertices or reference")
            }

            var shape = ShapeKey{positions: data.offset, relative: relative}
            if next == refKey
            {
                result.baseIndex = index
                result.basis     = {data.offset, 12}
            }
            else
            {
                let group = try document.name(item, try document.field(item, "vgroup"))
                shape.masked = not group.isEmpty()
                if shape.masked
                {
                    scene.noteIgnored("Blender vertex-group-masked shape keys")
                }
                else
                {
                    result.targetCount += 1
                    if (try document.numberIf(item, "flag") & 1) == 0
                    {
                        shape.weight = try document.floatIf(item, "curval", 0)
                    }
                }
            }

            result.keys.add(shape)
            next = try document.pointerIf(item, "next")
            if index % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        if next or not result.basis.offset
        {
            fail invalidError("Blender shape key list does not contain its declared basis and keys")
        }

        return result
    }

    mtd const apply(document: *const Document, primitive: *Primitive, vertices: [..] const u32, weights: *Array!{f32}, budget: u64) fail
    {
        if not .targetCount
        {
            return
        }

        if primitive.positions.count > budget / .targetCount
        {
            fail limitError("Blender shape keys exceed the morph offset limit")
        }

        primitive.targets.reserve(.targetCount)
        weights.reserve(.targetCount)
        for key, index in .keys where index != .baseIndex and not key.masked
        {
            let reference = .keys[key.relative]
            var target: MorphTarget
            target.positions.reserve(primitive.positions.count)
            for vertex in primitive.positions.count
            {
                let source = vertices.count ? vertices[vertex] : vertex
                let a      = document.reader.vectorAt(key.positions + source * 12)
                let b      = document.reader.vectorAt(reference.positions + source * 12)
                let delta  = a - b
                if not delta.isFinite()
                {
                    fail invalidError("Blender shape key position delta is not finite")
                }

                target.positions.add(delta)
                if vertex % 4096 == 0
                {
                    try checkImportCancellation("Blender")
                }
            }

            primitive.targets.add(#move target)
            weights.add(key.weight)
        }
    }
}
