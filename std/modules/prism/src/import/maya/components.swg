#global namespace Maya

using Core, Core.Math, Core.Errors

// Returns the object group of the first mesh instance, when the plug names one.
func objectGroup(plug: string)->u32
{
    var tail: string = ""
    for prefix in ["iog[0].og[", "iog.og[",
                   "instObjGroups[0].objectGroups[", "instObjGroups.objectGroups["]
    {
        if Utf8.startsWith(plug, prefix)
        {
            tail = plug[prefix.count until]
            break
        }
    }

    if tail.count == 0
    {
        return Missing
    }

    let end = Utf8.indexOf(tail, ']')
    if end == Swag.U64.Max
    {
        return Missing
    }

    return catch StrConv.toU32(tail[until end]) { return Missing }
}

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
    for cast(u64, count)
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
    for entries
    {
        let kind  = cast(string, try cursor.take(4))
        let count = try cursor.read!{u32}()
        if kind != "CMDF"
        {
            try cursor.skip(cast(u64, count) * 8)
            continue
        }

        for count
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
