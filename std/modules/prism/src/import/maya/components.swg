#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

struct MeshObjectPlug
{
    instance, group: u32 = Missing
    valid: bool
}

func meshObjectPlug(plug: string)->MeshObjectPlug
{
    var instance     = Missing
    var tail: string = ""
    for prefix in ["iog", "instObjGroups"]
    {
        if Utf8.startsWith(plug, prefix)
        {
            tail = plug[prefix.count until]
            break
        }
    }

    if tail.count == 0
    {
        return {valid: plug == "iog" or plug == "instObjGroups"}
    }

    if tail[0] == '['
    {
        let end = Utf8.indexOf(tail, ']')
        if end == Swag.U64.Max
        {
            return {}
        }

        instance = catch StrConv.toU32(tail[1 until end]) { return {} }
        if instance == Missing
        {
            return {}
        }

        tail = tail[end + 1 until]
    }

    if tail.count == 0
    {
        return {instance, Missing, true}
    }

    for prefix in [".og[", ".objectGroups["]
    {
        if Utf8.startsWith(tail, prefix)
        {
            let end = Utf8.indexOf(tail, ']')
            if end == Swag.U64.Max
            {
                return {}
            }

            let group = catch StrConv.toU32(tail[prefix.count until end]) { return {} }
            return {instance, group, group != Missing}
        }
    }

    return {}
}

func objectGroupKey(plug: MeshObjectPlug)->u64
    => Math.make64(plug.instance == Missing ? 0 : plug.instance, plug.group)

func isGroupComponents(plug: string)->bool
    => Utf8.endsWith(plug, ".gcl") or Utf8.endsWith(plug, ".objectGrpCompList")

func readComponents(reader: *Reader)->Array!{IndexRange} fail
{
    let count = try reader.integer()
    if count < 0 or cast(u64, count) > reader.text.count
    {
        fail InvalidFormatError{"Maya ASCII component list count exceeds the input"}
    }

    var result: #returntype
    for _ in cast(u64, count)
    {
        let component = try reader.take()
        if Utf8.startsWith(component, "f[")
        {
            result.add(component == "f[*]" ? {0, Missing} : try IndexRange.parse(component[2 until]))
        }
    }

    return result
}

func readBinaryComponents(cursor: *BinaryCursor)->Array!{IndexRange} fail
{
    let entries = try cursor.read!{u32}()
    var result: #returntype
    for _ in entries
    {
        let kind  = cast(string, try cursor.take(4))
        let count = try cursor.read!{u32}()
        if kind != "CMDF"
        {
            try cursor.skip(cast(u64, count) * 8)
            continue
        }

        for _ in count
        {
            let first = try cursor.read!{u32}()
            let last  = try cursor.read!{u32}()
            if first > last or first >= Missing
            {
                fail InvalidFormatError{"Maya Binary face component range is out of order"}
            }

            result.add({first, last})
        }
    }

    return result
}
