#global internal
#global namespace Viewers.MarkdownText

using Core, Pixel

private var g_FontFamilies: HashTable!{String, #type [FontFamilyStyle.count] maybe *const TypeFace}
private var g_FontLock:     Swag.Mutex

// Returns the type faces of the first installed system family among `names`, one per style.
//
// Each family list is resolved once. Missing system fonts keep the viewer's embedded fallback;
// no document theme installs, downloads or ships font files.
func systemFaces(names: [..] const string)->[FontFamilyStyle.count] maybe *const TypeFace
{
    Memory.useProcessAllocator()
    var key: String
    for name in names
    {
        key += name
        key += ";"
    }

    Sync.scopedLock(ref g_FontLock)
    if let found = g_FontFamilies.tryFind(key)
    {
        return found.value
    }

    var result: #returntype
    for name in names
    {
        let family = FontFamily.findSystemFont(name)
        if family.name.isEmpty()
        {
            continue
        }

        for index in FontFamilyStyle.count
        {
            result[index] = catch FontFamily.createTypeFace(family, FontFamilyStyleValues[index]) orelse null
        }

        if result[0] != null
        {
            break
        }
    }

    g_FontFamilies.add(key, result)
    return result
}
