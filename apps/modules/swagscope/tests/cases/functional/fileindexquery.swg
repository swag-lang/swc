#global #[Swag.StrictSafety]
#global private

using Core, Swag, Gui

// Every query answers the index and a displayed path alike.
#test
{
    let root = Testing.tempFilePath("scope-query-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    for folder in ["Bistro", "Bistro/night", "Other Models", "Other Models/chairs"]
    {
        expect Directory.create(Path.combine(root, folder))
    }

    for file in ["Bistro/scene.glb", "Bistro/night/lamp.gltf", "Bistro/notes.txt", "Other Models/chairs/red chair.glb",
                 "Other Models/old_bistro.glb"]
    {
        expect File.writeAllText(Path.combine(root, file), "x")
    }

    var index: FileIndex.Index
    expect index.begin(root)
    while index.advance() {}

    func check(index: *const FileIndex.Index, text: string, expected: [..] const string, indexOrder = false)
    {
        let query = FileSearchQuery.create(text)
        let root  = index.path(0)
        var ids: Array!{u32}
        let count = query.search(index, ref ids, Swag.U64.Max)
        Swag.require(count == expected.count and ids.count == count, text)
        for id, position in ids
        {
            if indexOrder
            {
                // Equally ranked matches follow index order, which depends on directory enumeration.
                Swag.require(position == 0 or ids[position - 1] < id, text)
                var found = false
                for path in expected where Path.equals(index.path(id), Path.combine(root, path))
                {
                    found = true
                    break
                }

                Swag.require(found, text)
            }
            else
            {
                Swag.require(Path.equals(index.path(id), Path.combine(root, expected[position])), text)
            }
        }

        var matched: u64
        for id in cast(u32, index.count())
        {
            if query.matches(index.path(id), index.entry(id).attributes.has(.Directory))
            {
                matched += 1
            }
        }

        Swag.require(matched == count, text)
        Swag.require(query.search(index, ref ids, 1) == count and ids.count == Math.min(count, 1), text)
    }

    // A name carrying every word comes before one completed by its folders.
    check(ref index, "bistro .glb", ["Other Models/old_bistro.glb", "Bistro/scene.glb"])
    check(ref index, ".glb bistro", ["Other Models/old_bistro.glb", "Bistro/scene.glb"])
    check(ref index, "scene .glb", ["Bistro/scene.glb"])
    check(ref index, "bistro scene|lamp", ["Bistro/scene.glb", "Bistro/night/lamp.gltf"])
    check(ref index, "bistro .gl !night !old", ["Bistro/scene.glb"])
    check(ref index, "\"red chair\"", ["Other Models/chairs/red chair.glb"])
    check(ref index, "*.gl?", ["Bistro/scene.glb", "Other Models/old_bistro.glb", "Other Models/chairs/red chair.glb"], indexOrder: true)
    check(ref index, "bistro absent", [])

    // Folder terms combine with the others, and keep the spaces of a pasted path.
    check(ref index, "bistro/ .gltf", ["Bistro/night/lamp.gltf"])
    check(ref index, "bistro/*.glb", ["Bistro/scene.glb"])
    check(ref index, "Other Models/.glb !old", ["Other Models/chairs/red chair.glb"])
    check(ref index, Format.toString("%/Other Models/red", root), ["Other Models/chairs/red chair.glb"])
}

#test
{
    let query = FileSearchQuery.create("bistro .glb")
    let whole = query.describe("bistro_a.glb")
    let part  = query.describe("scene.glb")
    Swag.require(whole.spans.count == 2 and whole.spans[0].start == 0 and whole.spans[0].count == 6)
    Swag.require(part.spans.count == 1 and part.spans[0].start == 5 and part.spans[0].count == 4)
    Swag.require(whole.score > part.score and part.score > 0)
}
