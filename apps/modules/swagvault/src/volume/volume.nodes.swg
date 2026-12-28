#global #[Swag.StrictSafety]

using Core

// Splits a path into its names, on either separator.
//
// Windows never allows '/' inside a name, so a '/' that reaches the volume can only be a
// separator a caller left unconverted: a verbatim `\\?\` path skips the conversion Win32 applies
// to every other path. Keeping it inside a name would store an entry Windows can neither list
// under its directory nor open, which is how a container came to hold hundreds of unreachable
// files under names such as `vid/clip.mp4`.
private func splitPath(path: string)->Array!{string}
{
    var result: #returntype
    let bytes = cast([..] const u8, path)
    var start = 0_u64
    for i in bytes.count + 1
    {
        if i < bytes.count and bytes[i] != cast(u8, '\\') and bytes[i] != cast(u8, '/')
        {
            continue
        }

        if i > start
        {
            let name: string = cast(string, bytes[start until i])
            result.add(name)
        }

        start = i + 1
    }

    return result
}

impl Volume
{
    // Navigation through the node lookup; each returns null when there is no such node.
    mtd nodeById(id: u64)->maybe *Node
        where result from .nodes
    {
        let index = .nodeLookup.nodePosition(id)
        return index != Swag.U64.Max ? ref .nodes[index] : null
    }

    mtd findChild(parentId: u64, name: string)->maybe *Node
    {
        let id = .nodeLookup.childId(parentId, name)
        return id != Swag.U64.Max ? .nodeById(id) : null
    }

    mtd firstChild(parentId: u64)->maybe *Node
    {
        let id = .nodeLookup.firstChildId(parentId)
        return id ? .nodeById(id) : null
    }

    mtd nextSibling(id: u64)->maybe *Node
    {
        let nextId = .nodeLookup.nextSiblingId(id)
        return nextId ? .nodeById(nextId) : null
    }

    mtd resolve(path: string)->maybe *Node
    {
        let parts   = splitPath(path)
        var current = .nodeById(RootNodeId)
        if not current
        {
            return null
        }

        for part in parts
        {
            current = .findChild(current.id, part)
            if not current
            {
                return null
            }
        }

        return current
    }

    // The directory that holds `path`, and the last name of the path; a null parent when a
    // directory on the way is missing.
    mtd resolveParent(path: string)->struct {parent: maybe *Node, name: string}
        where result from me or path
    {
        let parts = splitPath(path)
        if parts.isEmpty()
        {
            return {parent: null, name: ""}
        }

        var parent = .nodeById(RootNodeId)
        if not parent
        {
            return {parent: null, name: parts[parts.count - 1]}
        }

        for i in 0 until parts.count - 1
        {
            parent = .findChild(parent.id, parts[i])
            if not parent or not parent.isDirectory()
            {
                return {parent: null, name: parts[parts.count - 1]}
            }
        }

        return {parent: parent, name: parts[parts.count - 1]}
    }

    // Creates an in-memory node and leaves its journal commit to the caller.
    // The WinFsp lifecycle uses this to combine create, initial writes, and
    // cleanup metadata into one durable record.
    mtd createNodePending(path: string, directory: bool, attributes: u32, security: [..] const u8)->u64 fail
        where ends .nodes
        where ends .touched
        where ends .metadataTouched
        where ends .nodeLookup
        where ends .touchedSet
    {
        try .requireWritable()
        if not .nextNodeId
        {
            fail volumeError(.Corrupted)
        }

        if .nodes.count >= MaximumNodeCount or .nextNodeId == Swag.U64.Max
        {
            fail volumeError(.DiskFull)
        }

        let {parent, name} = .resolveParent(path)
        if parent == null or not parent.isDirectory()
        {
            fail volumeError(.NotFound)
        }

        if not name.count or name == "." or name == ".."
        {
            fail volumeError(.InvalidInput)
        }

        if name.count > MaximumNameSize or security.count > MaximumSecuritySize
        {
            fail volumeError(.InvalidInput)
        }

        if .findChild(parent.id, name)
        {
            fail volumeError(.AlreadyExists)
        }

        let now = volumeTimeNow()
        var node: Node
        node.id         = .nextNodeId
        node.parentId   = parent.id
        node.name       = name
        node.attributes = attributes
        if directory
        {
            node.attributes |= FileAttributeDirectory
        }
        else
        {
            node.attributes &= ~FileAttributeDirectory
        }

        if not node.attributes
        {
            node.attributes = FileAttributeNormal
        }

        node.creationTime   = now
        node.lastAccessTime = now
        node.lastWriteTime  = now
        node.changeTime     = now
        node.security.add(security)
        .nextNodeId += 1
        let result = node.id
        .nodes.add(#move node)
        let indexed = .nodeLookup.add(ref .nodes[.nodes.count - 1], .nodes.count - 1)
        Swag.assert(indexed)
        .touch(result)
        .scalarsDirty = true
        return result
    }

    // Creates one node as a complete durable volume operation.
    mtd createNode(path: string, directory: bool, attributes: u32, security: [..] const u8)->u64 fail
        where ends .nodes
        where ends .touched
        where ends .blocks.deferredFree
        where ends .blocks.free
        where ends .metadataTouched
        where ends .metadataPages
        where ends .removed
        where ends .nodeLookup
        where ends .metadataTouchedSet
        where ends .touchedSet
    {
        let result = try .createNodePending(path, directory, attributes, security)
        try .commit()
        return result
    }

    mtd nodeIndex(id: u64)->u64 => .nodeLookup.nodePosition(id)

    mtd removeNodeAt(index: u64)
        where ends .nodes
    {
        Swag.assert(index < .nodes.count)
        .nodeLookup.remove(ref .nodes[index])
        .nodes.removeAt(index)
        if index < .nodes.count
        {
            .nodeLookup.updateNodePosition(.nodes[index].id, index)
        }
    }

    mtd hasChildren(id: u64)->bool => .nodeLookup.hasChildren(id)

    // Deletes a file or an empty directory, and commits.
    mtd deleteNode(id: u64) fail
        where ends .blocks.deferredFree
        where ends .nodes
        where ends .removed
        where ends .touched
        where ends .blocks.free
        where ends .metadataTouched
        where ends .metadataPages
        where ends .metadataTouchedSet
        where ends .touchedSet
    {
        try .requireWritable()
        if id == RootNodeId
        {
            fail volumeError(.AccessDenied)
        }

        let index = .nodeIndex(id)
        if index == Swag.U64.Max
        {
            return
        }

        if .nodes[index].isDirectory() and .hasChildren(id)
        {
            fail volumeError(.DirectoryNotEmpty)
        }

        var blocks = #move .nodes[index].blocks
        .freeNodeBlocks(id, #move blocks)
        .removeNodeAt(index)

        // A node that is being deleted must leave the pending set, or the
        // journal record would describe a node that no longer exists.
        .drop(id)
        try .commit()
    }

    // Moves a node to `newPath`, over an existing target of the same kind when `replace` allows
    // it, and commits.
    mtd renameNode(id: u64, newPath: string, replace: bool) fail
        where ends me
    {
        try .requireWritable()
        if id == RootNodeId
        {
            fail volumeError(.AccessDenied)
        }

        let {parent, name} = .resolveParent(newPath)
        if parent == null or not parent.isDirectory()
        {
            fail volumeError(.NotFound)
        }

        if not name.count or name == "." or name == ".." or name.count > MaximumNameSize
        {
            fail volumeError(.InvalidInput)
        }

        let source = .nodeById(id)
        if not source
        {
            fail volumeError(.NotFound)
        }

        let destinationParentId = parent.id
        let sourceIsDirectory   = source.isDirectory()

        // Reject a cycle before replacing anything: a failed move must leave both names intact.
        if sourceIsDirectory
        {
            var ancestor  = destinationParentId
            var remaining = .nodes.count
            while ancestor != RootNodeId
            {
                if ancestor == id
                {
                    fail volumeError(.InvalidInput)
                }

                if not remaining
                {
                    fail volumeError(.Corrupted)
                }

                remaining -= 1
                let ancestorNode = .nodeById(ancestor)
                if not ancestorNode
                {
                    fail volumeError(.Corrupted)
                }

                ancestor = ancestorNode.parentId
            }
        }

        let existing = .findChild(parent.id, name)
        if existing and existing.id != id
        {
            if not replace
            {
                fail volumeError(.AlreadyExists)
            }

            if existing.isDirectory() != sourceIsDirectory
            {
                fail volumeError(.InvalidInput)
            }

            if existing.isDirectory() and .hasChildren(existing.id)
            {
                fail volumeError(.DirectoryNotEmpty)
            }

            let existingId    = existing.id
            let existingIndex = .nodeIndex(existingId)
            var blocks        = #move .nodes[existingIndex].blocks
            .freeNodeBlocks(existingId, #move blocks)
            .removeNodeAt(existingIndex)
            .drop(existingId)
        }

        let updated = unwrap .nodeById(id)

        // The name is a view of 'newPath'. It is read again because the removal above ends every
        // view 'resolveParent' may have taken from this volume.
        let nameParts    = splitPath(newPath)
        let indexUpdated = .nodeLookup.changeParent(updated, destinationParentId, nameParts[nameParts.count - 1])
        Swag.assert(indexUpdated)
        updated.changeTime = volumeTimeNow()
        .touchMetadata(id)
        try .commit()
    }
}
