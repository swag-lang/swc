#global namespace Maya

using Core, Core.Math, Core.Errors

// Every DAG path past the first of a node is a copy that keeps its full path, and each level of
// instanced parents can double their number. Both bounds hold whatever the file size is.
private const MaxInstancedNodes     = 1024_u64 * 1024
private const MaxInstancedPathBytes = 256_u64 * 1024 * 1024

struct DagParentLink
{
    parent, child:   u32
    inheritMaterial: bool
}

// Parent links name Maya objects. The aliases give each reachable path its own Prism node.
struct DagInstances
{
    links:   Array!{DagParentLink}
    aliases: HashTable!{u32, Array!{u32}}

    private
    {
        parents:    HashSet!{u64}
        unresolved: bool
    }
}

impl DagInstances
{
    mtd add(parent, child: u32, inheritMaterial: bool)
    {
        let edge = Math.make64(parent, child)
        if not .parents.contains(edge)
        {
            discard .parents.add(edge)
            .links.add({parent, child, inheritMaterial})
        }
    }

    mtd const hasLink(parent, child: u32)->bool => .parents.contains(Math.make64(parent, child))

    mtd const at(source, instance: u32)->u32
    {
        if instance == 0
        {
            return source
        }

        let paths = .aliases.tryFind(source)
        return paths and instance <= paths.value.count ? paths.value[instance - 1] : Missing
    }

    mtd const publish(scene: *Scene)
    {
        if .unresolved
        {
            scene.noteIgnored("Maya unresolved DAG instance paths")
        }
    }
}

impl Document
{
    mtd readParents() fail
    {
        var names: Array!{string}
        var add, world, noConnections = false
        while .reader.token.isArgument()
        {
            let flag  = .reader.token.isFlag()
            let value = try .reader.take()
            if not flag
            {
                names.add(value)
                continue
            }

            switch value
            {
            case "-add", "-addObject":    add = true
            case "-w", "-world":          world = true
            case "-nc", "-noConnections": noConnections = true
            default: break
            }
        }

        if not add
        {
            return
        }

        if names.count < (world ? 1 : 2)
        {
            fail InvalidFormatError{"Maya DAG instance needs a source and a parent path or the world flag"}
        }

        var parent = Missing
        if not world
        {
            let name = names.back()
            names.removeBack()
            parent = .findNode(name)
            if parent == Missing
            {
                .dag.unresolved = true
                return
            }
        }

        for name in names
        {
            let child = .findNode(name)
            if child == Missing
            {
                .dag.unresolved = true
            }
            else if parent != .nodes[child].parent
            {
                .dag.add(parent, child, not noConnections)
            }
        }
    }

    mtd expandDag(options: ImportOptions) fail
    {
        if .dag.links.isEmpty()
        {
            return
        }

        let originals = .nodes.count
        var children: Array!{Array!{DagParentLink}}
        children.resize(originals)
        for ref node, index in .nodes where node.parent != Missing
        {
            children[node.parent].add({node.parent, cast(u32, index), true})
        }

        for link in .dag.links where link.parent != Missing
        {
            children[link.parent].add(link)
        }

        let order = try validateDag(children.toSlice())
        try .checkExpansion(children.toSlice(), order.toSlice(), options)

        // Keep the original creation order. Additional paths follow the order of the saved
        // parent links, then each additional copy's descendants follow the source child order.
        var instances: u64
        for link in .dag.links
        {
            try .expandPath(link, link.parent, options, ref instances)
        }

        var path = originals
        while path < .nodes.count
        {
            let source = .nodes[path].prototype
            let inheritMaterial = .nodes[path].inheritMaterial
            for link in children[source]
            {
                let next = DagParentLink{link.parent, link.child, link.inheritMaterial and inheritMaterial}
                try .expandPath(next, cast(u32, path), options, ref instances)
            }

            path += 1
        }
    }

    // Counts the copies and the bytes of their paths before any of them is made. `order` lists
    // every node after all of its parents.
    private mtd const checkExpansion(children: [..] const Array!{DagParentLink}, order: [..] const u32, options: ImportOptions) fail
    {
        var paths, bytes: Array!{u64}
        paths.resize(.nodes.count)
        bytes.resize(.nodes.count)
        for ref node, index in .nodes where node.parent == Missing
        {
            paths[index] = 1
            bytes[index] = 1 + node.name.count
        }

        for link in .dag.links where link.parent == Missing
        {
            paths[link.child] += 1
            bytes[link.child] += 1 + .nodes[link.child].name.count
        }

        let maxCopies = Math.min(options.maxNodes, MaxInstancedNodes)
        var copies, copiedBytes: u64
        for parent, index in order
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya")
            }

            // Failing here also keeps the sums below far from overflowing.
            copies      += paths[parent] - 1
            copiedBytes += bytes[parent] - .nodes[parent].path.length
            if copies > maxCopies
            {
                fail limitError("Maya DAG instance expansion exceeds the limit of % nodes", maxCopies)
            }

            if copiedBytes > MaxInstancedPathBytes
            {
                fail limitError("Maya DAG instance paths exceed the limit of % bytes", MaxInstancedPathBytes)
            }

            for edge in children[parent]
            {
                paths[edge.child] += paths[parent]
                bytes[edge.child] += bytes[parent] + paths[parent] * (1 + .nodes[edge.child].name.count)
            }
        }
    }

    private mtd expandPath(link: DagParentLink, parent: u32, options: ImportOptions, instances: *u64) fail
    {
        try checkImportCancellation("Maya")
        if .nodes.count >= Missing
        {
            fail limitError("Maya DAG instance expansion exceeds the node index range")
        }

        let shape = .nodes[link.child].shape
        if shape != Missing and .shapes[shape].faceCount != 0 and not .shapes[shape].intermediate
        {
            if deref instances >= options.maxInstances
            {
                fail limitError("Maya scene exceeds the limit of % additional mesh placements", options.maxInstances)
            }

            deref instances += 1
        }

        discard try .appendAlias(link, parent)
    }
}

// Returns the nodes in an order that places each one after all of its parents.
private func validateDag(children: [..] const Array!{DagParentLink})->Array!{u32} fail
{
    var pending: Array!{u64}
    pending.resize(children.count)
    for ref edges, index in children
    {
        if index % 4096 == 0
        {
            try checkImportCancellation("Maya")
        }

        for edge in edges
        {
            pending[edge.child] += 1
        }
    }

    var ready: Array!{u32}
    for count, index in pending where count == 0
    {
        ready.add(cast(u32, index))
    }

    var head = 0_u64
    while head < ready.count
    {
        let parent = ready[head]
        for edge in children[parent]
        {
            pending[edge.child] -= 1
            if pending[edge.child] == 0
            {
                ready.add(edge.child)
            }
        }

        head += 1
    }

    if ready.count != children.count
    {
        fail InvalidFormatError{"Maya DAG instance parent links contain a cycle"}
    }

    return #move ready
}
