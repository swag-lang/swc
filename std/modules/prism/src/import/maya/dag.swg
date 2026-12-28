#global namespace Maya

using Core, Core.Math, Core.Errors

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

        try validateDag(children.toSlice())

        // Keep the original creation order. Additional paths follow the order of the saved
        // parent links, then each additional copy's descendants follow the source child order.
        var instances: u64
        for link in .dag.links
        {
            try .expandPath(link, link.parent, originals, options, ref instances)
        }

        var path = originals
        while path < .nodes.count
        {
            let source = .nodes[path].prototype
            let inheritMaterial = .nodes[path].inheritMaterial
            for link in children[source]
            {
                let next = DagParentLink{link.parent, link.child, link.inheritMaterial and inheritMaterial}
                try .expandPath(next, cast(u32, path), originals, options, ref instances)
            }

            path += 1
        }
    }

    private mtd expandPath(link: DagParentLink, parent: u32, originals: u64, options: ImportOptions, instances: *u64) fail
    {
        try checkImportCancellation("Maya")
        if .nodes.count - originals >= options.maxNodes or .nodes.count >= Missing
        {
            fail limitError("Maya DAG instance expansion exceeds the limit of % nodes", options.maxNodes)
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

private func validateDag(children: [..] const Array!{DagParentLink}) fail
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
}
