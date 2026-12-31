#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core

struct ActorAttachment
{
    key:  String
    node: u32
    root: s32
}

struct ActorAttachments
{
    nodes:   HashTable!{String, u32}
    parents: HashTable!{u32, u32}
    pending: Array!{ActorAttachment}
}

impl ActorAttachments
{
    mtd remember(key: #move String, node: u32)
        where ends .nodes
    {
        if key.isEmpty()
        {
            return
        }

        // Two placed objects claiming the same identity cannot resolve an import.
        if let prior = .nodes.tryFind(key)
        {
            prior.value = Swag.U32.Max
            return
        }

        .nodes[#move key] = node
    }

    mtd attach(scene: *Prism.Scene, node: u32, parent: s32)
        where ends .parents
        where ends scene.nodes
        where ends scene.roots
    {
        if parent < 0
        {
            scene.roots.add(node)
        }
        else
        {
            let index = cast(u32, parent)
            scene.nodes[index].children.add(node)
            .parents[node] = index
        }
    }

    mtd finish(scene: *Prism.Scene, report: *ImportReport) fail
        where ends .parents
        where ends scene.nodes
        where ends scene.roots
    {
        for ref pending in .pending
        {
            try checkCancellation()
            var parent = pending.root
            if let target = .nodes.tryFind(pending.key) where target.value != Swag.U32.Max and
                                                              .validParent(pending.node, target.value)
            {
                parent = cast(s32, target.value)
            }
            else
            {
                report.add(pending.key, .Component, .Approximate,
                           "An external Unreal component attachment could not be resolved. Used level-relative placement.")
            }

            .attach(scene, pending.node, parent)
        }
    }

    private mtd const validParent(node: u32, candidate: u32)->bool
    {
        var parent = candidate
        for _ in 128
        {
            if parent == node
            {
                return false
            }

            let next = .parents.tryFind(parent)
            if not next
            {
                return true
            }

            parent = next.value
        }

        return false
    }
}

// Builds the same level-scoped identity for an exported component and an
// import referring to it, retaining Unreal's numbered names along the chain.
func levelComponentKey(package: *const Package, reference: s32)->String
{
    var index = cast(s64, reference)
    var key: String
    for _ in 64
    {
        var name: string
        var number: u32
        if index > 0 and cast(u64, index) <= package.exports.count
        {
            let object = package.exports[cast(u64, index - 1)]
            name = package.name(object.nameIndex)
            number = object.number
            index = object.outer
        }
        else if index < 0 and cast(u64, -index) <= package.imports.count
        {
            let object = package.imports[cast(u64, -index - 1)]
            name = package.name(object.nameIndex)
            number = object.number
            index = object.outer
        }
        else
        {
            break
        }

        if name == "PersistentLevel" and not number
        {
            return String.toLower(key, .Unicode)
        }

        if not key.isEmpty()
        {
            key += ":"
        }

        key += name
        if number
        {
            key += Format.toString("_%", number - 1)
        }
    }

    return {}
}
