#global #[Swag.StrictSafety]
#global namespace Blender

using Core

struct ActionBinding
{
    address, slot: u64
}

// Reads stored actions and their bindings. NLA strips expose their source clips independently
// of the offsets, repetition, and blending used to assemble a Blender NLA timeline.
struct ActionReader
{
    #[Swag.View]
    document: *const Document
}

impl ActionReader
{
    mtd const bindings(source: Record, scene: *Scene)->Array!{ActionBinding} fail
        where ends scene.ignoredExtensions
    {
        var result: #returntype
        let pointer = try .document.pointerIf(source, "adt")
        if not pointer
        {
            return result
        }

        let data = try .document.record(try .document.requireBlock(pointer, source.owner), "AnimData")
        let current = try .document.pointerIf(data, "action")
        if current
        {
            result.add({current, try .document.numberIf(data, "slot_handle")})
        }

        if try .document.first(data, "drivers")
        {
            scene.noteIgnored("Blender animation drivers")
        }

        var trackAddress = try .document.first(data, "nla_tracks")
        var count = 0_u64
        while trackAddress
        {
            let track = try .document.record(try .document.requireBlock(trackAddress, data.owner), "NlaTrack")
            var stripAddress = try .document.first(track, "strips")
            while stripAddress
            {
                let strip = try .document.record(try .document.requireBlock(stripAddress, track.owner), "NlaStrip")
                let action = try .document.pointerIf(strip, "act")
                if action and try .document.numberIf(strip, "type") == 0
                {
                    let slot = try .document.numberIf(strip, "action_slot_handle")
                    result.add({action, slot})
                }

                stripAddress = try .document.pointerIf(strip, "next")
                count += 1
                if count > .document.blocks.count
                {
                    fail invalidError("Blender NLA strips contain a cycle")
                }
            }

            trackAddress = try .document.pointerIf(track, "next")
            count += 1
            if count > .document.blocks.count
            {
                fail invalidError("Blender NLA tracks contain a cycle")
            }

            try checkImportCancellation("Blender")
        }

        return result
    }

    mtd const curves(action: Record, slot: u64, scene: *Scene)->Array!{Record} fail
        where ends scene.ignoredExtensions
    {
        let layers = try .document.numberIf(action, "layer_array_num")
        if not layers
        {
            return try .legacyCurves(action)
        }

        if layers != 1
        {
            scene.noteIgnored("Blender multi-layer actions")
        }

        var result: #returntype
        let layerList = try .arrayOf(action, "layer_array", layers)
        let layer = try .arrayRecord(layerList, 0, "ActionLayer")
        let stripCount = try .document.count(layer, "strip_array_num", "strip_array_num")
        if not stripCount
        {
            return result
        }

        if stripCount != 1
        {
            scene.noteIgnored("Blender multi-strip actions")
        }

        let stripList = try .arrayOf(layer, "strip_array", stripCount)
        let strip = try .arrayRecord(stripList, 0, "ActionStrip")
        if try .document.numberIf(strip, "strip_type") != 0
        {
            scene.noteIgnored("Blender non-keyframe action strips")
            return result
        }

        let start = try .document.floatIf(strip, "frame_start", Swag.F32.Inf)
        let stop = try .document.floatIf(strip, "frame_end", Swag.F32.Inf)
        if Math.isFinite(start) or Math.isFinite(stop) or
           try .document.floatIf(strip, "frame_offset", 0) != 0
        {
            scene.noteIgnored("Blender action strip frame mapping")
        }

        let dataCount = try .document.count(action, "strip_keyframe_data_array_num", "strip_keyframe_data_array_num")
        let dataIndex = try .document.numberIf(strip, "data_index")
        if dataIndex >= dataCount
        {
            fail invalidError("Blender action strip does not name its keyframe data")
        }

        let dataList = try .arrayOf(action, "strip_keyframe_data_array", dataCount)
        let data = try .arrayRecord(dataList, dataIndex, "ActionStripKeyframeData")
        let bagCount = try .document.count(data, "channelbag_array_num", "channelbag_array_num")
        if not bagCount
        {
            return result
        }

        let bags = try .arrayOf(data, "channelbag_array", bagCount)
        for bagIndex in bagCount
        {
            let pointer = try .document.pointerArrayEntry(bags, bagIndex)
            let block = try .document.requireBlock(pointer, bags.owner)
            if block.structure >= .document.schema.structures.count
            {
                fail invalidError("Blender action channel bag has an invalid type")
            }

            let actual = .document.schema.structures[block.structure].name.toString()
            if actual != "ActionChannelBag" and actual != "ActionChannelbag"
            {
                fail invalidError("Blender action does not name a channel bag")
            }

            let bag = try .document.record(block, actual)
            if try .document.numberIf(bag, "slot_handle") != slot and (slot or bagCount != 1)
            {
                continue
            }

            let count = try .document.count(bag, "fcurve_array_num", "fcurve_array_num")
            if count
            {
                let list = try .arrayOf(bag, "fcurve_array", count)
                result.reserve(count)
                for index in count
                {
                    result.add(try .arrayRecord(list, index, "FCurve"))
                    if index % 4096 == 0
                    {
                        try checkImportCancellation("Blender")
                    }
                }
            }

            return result
        }

        return result
    }

    private mtd const legacyCurves(action: Record)->Array!{Record} fail
    {
        var result: #returntype
        if not .document.schema.find(action.structure, "curves")
        {
            return result
        }

        var current = try .document.first(action, "curves")
        while current
        {
            let curve = try .document.record(try .document.requireBlock(current, action.owner), "FCurve")
            result.add(curve)
            current = try .document.pointerIf(curve, "next")
            if result.count > .document.blocks.count
            {
                fail invalidError("Blender action curves contain a cycle")
            }

            if result.count % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        return result
    }

    private mtd const arrayOf(parent: Record, name: string, count: u64)->Block fail
    {
        if count > .document.blocks.count
        {
            fail invalidError("Blender action pointer count exceeds the file's blocks")
        }

        let pointer = try .document.pointerIf(parent, name)
        let array = try .document.requireBlock(pointer, parent.owner)
        discard try .document.pointerArrayEntry(array, count - 1)
        return array
    }

    private mtd const arrayRecord(array: Block, index: u64, type: string)->Record fail
    {
        let address = try .document.pointerArrayEntry(array, index)
        return try .document.record(try .document.requireBlock(address, array.owner), type)
    }
}
