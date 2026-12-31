#global #[Swag.StrictSafety]
#global internal

using Core

struct ExplorerFolderSize
{
    bytes:    u64
    complete: bool
}

private const NoFolder = Swag.U32.Max

private struct FolderSizeNode
{
    name:    String
    parent:  u32 = NoFolder
    child:   u32 = NoFolder
    sibling: u32 = NoFolder
    size:    ExplorerFolderSize
}

struct ExplorerFolderSizes
{
    root: String
    private nodes: Array!{FolderSizeNode}
}

impl ExplorerFolderSizes
{
    func build(index: *const FileIndex.Index, checkpoint: FileIndex.Checkpoint)->ExplorerFolderSizes
    {
        if not index.count() or index.isNamesOnly()
        {
            return {}
        }

        var result: #returntype
        result.root = index.path(0)
        var directories: Array!{u32}
        directories.resize(index.count())
        let complete = index.failures() == 0
        for offset in index.count()
        {
            if offset % 4096 == 0 and not checkpoint()
            {
                return {}
            }

            let id     = cast(u32, offset)
            let entry  = index.entry(id)
            let parent = id ? directories[entry.parent] : NoFolder
            if not entry.attributes.has(.Directory)
            {
                result.nodes[parent].size.bytes += entry.size
                continue
            }

            let node    = cast(u32, result.nodes.count)
            let sibling = parent != NoFolder ? result.nodes[parent].child : NoFolder
            result.nodes.add({name: index.name(id), parent: parent, sibling: sibling,
                              size: {complete: complete and index.directoryScanned(id)}})
            directories[id] = node
            if parent != NoFolder
            {
                result.nodes[parent].child = node
            }
        }

        for ref node, offset in result.nodes.reversed()
        {
            if offset % 4096 == 0 and not checkpoint()
            {
                return {}
            }

            if node.parent == NoFolder
            {
                continue
            }

            let parent = ref result.nodes[node.parent].size
            parent.bytes    += node.size.bytes
            parent.complete = parent.complete and node.size.complete
        }

        return result
    }

    mtd const apply(folder: string, entries: [..] ExplorerEntry)->bool
    {
        let id = .findFolder(folder)
        var sizes: HashTable!{String, ExplorerFolderSize}
        if id != NoFolder
        {
            var child = .nodes[id].child
            while child != NoFolder
            {
                let node = ref .nodes[child]
                if node.size.complete or node.size.bytes
                {
                    let name = WINDOWS ? node.name.toUpper(.Unicode) : node.name
                    discard sizes.add(name, node.size)
                }

                child = node.sibling
            }
        }

        var changed: bool
        for ref entry in entries where entry.directory
        {
            let name = WINDOWS ? entry.name.toUpper(.Unicode) : entry.name
            let size = sizes.tryFind(name)?.value orelse ExplorerFolderSize{}
            if entry.folderSize.bytes != size.bytes or entry.folderSize.complete != size.complete
            {
                entry.folderSize = size
                changed = true
            }
        }

        return changed
    }

    private mtd const findFolder(folder: string)->u32
    {
        if .nodes.isEmpty()
        {
            return NoFolder
        }

        var names: Array!{string}
        var path = folder
        while not Path.equals(path, .root)
        {
            let name   = Path.fileName(path) orelse ""
            let parent = Path.directoryName(path) orelse ""
            if not name.count or not parent.count or parent == path
            {
                return NoFolder
            }

            names.add(name)
            path = parent
        }

        var id = 0_u32
        for name in names.reversed()
        {
            id = .nodes[id].child
            while id != NoFolder and not Path.equals(.nodes[id].name, name)
            {
                id = .nodes[id].sibling
            }

            if id == NoFolder
            {
                return NoFolder
            }
        }

        return id
    }
}
