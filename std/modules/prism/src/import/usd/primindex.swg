#global namespace Usd

using Core

// How a site contributes to a prim. Among siblings, an earlier kind is stronger.
enum ArcKind: u8
{
    Root
    Inherit
    Variant
    Relocate     // Where the layer stack moves a prim from.
    Reference
    Payload
    Specialize
}

// Sites that contribute to one prim, and arcs between a site and the prim. A chain of arcs cannot
// come back to itself, but a hostile file can make the sites multiply at each step.
private const MaxIndexNodes = 16384_u64
private const MaxArcDepth   = 200_u32

// Nesting of the prims whose arcs are resolved to resolve the one of another prim.
private const MaxIndexNesting = 400_u64

// Sites of the indices that a cycle cut short, which nothing reuses.
private const MaxCycleNodes = 262144_u64

const NoIndexNode = Swag.U32.Max

// The arcs of a site that are not followed yet, all those of a stage before any of the next one:
// a class that a reference already leads to is not followed again.
enum ArcStage: u8 { Relocates, References, Inherits, Specializes, Done }

// A site, a path in a layer stack, that contributes opinions to a prim.
struct IndexNode
{
    kind:       ArcKind
    parent:     u32 = NoIndexNode     // Site whose arc leads here.
    origin:     u32 = NoIndexNode     // For the image of a class in a referencing layer stack: the node it is implied by.
    sibling:    u32                   // Order of the arc among those of its kind and site.
    below:      u32                   // Levels of namespace between the prim whose arc this is and this prim.
    joined:     u32                   // Levels of namespace between this prim and the one whose index the site joined.
    depth:      u32                   // Arcs up to the root.
    stack:      u32                   // Index in `LayerSet.stacks`.
    path:       String                // Without the variants the site is in.
    map:        u32                   // Namespace of the parent, index in `Indexer.maps`.
    rootMap:    u32                   // Namespace of the stage.
    offset:     LayerOffset           // To the time of the stage.
    specs:      Array!{SiteSpec}      // Strongest first.
    variantSet: String
    variant:    String
    isVariant:  bool         // Whether the site is in the content of a variant.
    hasClips:   bool         // Whether value clips are there, or around: they can replace weaker opinions without having a prim.
    pending:    ArcStage     // Arcs authored here that are still to follow.
    isImplied:  bool         // Whether a class is carried on to the referencing layer stacks.
}

// Every site that contributes to one prim, as the tree of the arcs that lead to them.
struct PrimIndex
{
    nodes: Array!{IndexNode}     // Parents and origins before the nodes that name them. The first one is the root.

    // For an instance, whether each node contributes to the prims below. The content of an instance
    // comes from its own arcs alone, so that it is the same for all of them. Empty for another prim.
    isShared: Array!{bool}

    // While the site of an arc is resolved, the index that has the arc and its node there. Null
    // for an index that does not depend on who asks for it.
    outer:     maybe *const PrimIndex
    outerNode: u32
    nesting:   u32

    // What a class arc brings from the prims around its target has every site once.
    isUnique: bool

    // Targets of references that have no opinion. A class does not lead to them again.
    emptySites: Array!{EmptySite}
}

private struct EmptySite
{
    stack: u32
    path:  String
}

private func isClassArc(kind: ArcKind)->bool => kind == .Inherit or kind == .Specialize

// Orders the sites of an index by strength.
private struct SiteWalk
{
    index:      *const PrimIndex
    children:   Array!{Array!{u32}}     // Of each node, strongest first.
    order:      Array!{u32}             // The nodes visited so far.
    ranks:      Array!{u32}             // Place of each node among those of its container.
    containers: Array!{u32}             // Closest specialized site around each node, or `NoIndexNode`.
}

private impl SiteWalk
{
    // Adds `node` with what is below it to the order, except the specialized sites.
    mtd visit(node: u32)
    {
        .order.add(node)
        for child in .children[node] where .index.nodes[child].kind != .Specialize
        {
            .visit(child)
        }
    }

    // Tells where every node is.
    mtd rankSites()
    {
        func rank(walk: *SiteWalk, node, container: u32, next: *u32)
        {
            walk.ranks[node]      = deref next
            walk.containers[node] = container
            deref next            += 1
            for child in walk.children[node]
            {
                rank(walk, child, walk.index.nodes[node].kind == .Specialize ? node : container, next)
            }
        }

        .ranks.resize(.children.count)
        .containers.resize(.children.count)
        var next = 0_u32
        rank(me, 0, NoIndexNode, ref next)
    }

    // Returns the authored arc that the specialized site `node` stands for, and how many layer stacks
    // carried it from there.
    mtd const sourceOf(node: u32)->struct {node, distance: u32}
    {
        var result: #returntype = {node, 0}
        while .index.nodes[result.node].origin != NoIndexNode
        {
            result.node     = .index.nodes[result.node].origin
            result.distance += 1
        }

        return result
    }

    // Reports whether `node` is `around` or below it.
    mtd const isInside(node, around: u32)->bool
    {
        var current = node
        while current != NoIndexNode and current != around
        {
            current = .index.nodes[current].parent
        }

        return current == around
    }

    // Compares the strength of two specialized sites, which OpenUSD copies under the root of the index
    // when they join it. The result is negative when `a` is stronger.
    mtd const compareSpecialized(a, b: u32)->s32
    {
        let first  = .sourceOf(a)
        let second = .sourceOf(b)

        // The prim itself passes before the ones around it, but not before what leads to it.
        if not .isInside(first.node, second.node) and not .isInside(second.node, first.node)
        {
            let depths = .index.nodes[a].joined <=> .index.nodes[b].joined
            if depths != 0
            {
                return depths
            }
        }

        if first.node != second.node
        {
            return .comparePlaces(first.node, second.node)
        }

        // Both stand for one arc, that layer stacks carried further. The original of the image that is
        // under the root comes after it.
        let firstOrigin  = .originOf(a)
        let secondOrigin = .originOf(b)
        if firstOrigin == secondOrigin
        {
            return .index.nodes[a].parent == 0 ? -1 : 1
        }

        let depths = .hierarchyDepth(firstOrigin) <=> .hierarchyDepth(secondOrigin)
        if depths != 0
        {
            return depths
        }

        // What the referencing layer stacks say of a site comes first, the outermost before.
        let distanceA = first.distance + (.index.nodes[a].parent == 0 ? 0_u32 : 1)
        let distanceB = second.distance + (.index.nodes[b].parent == 0 ? 0_u32 : 1)
        return distanceA != distanceB ? distanceB <=> distanceA : .comparePlaces(firstOrigin, secondOrigin)
    }

    // Returns the node that the copy of `node` under the root comes from: itself, unless it is there
    // already.
    mtd const originOf(node: u32)->u32
    {
        let site = ref .index.nodes[node]
        return site.parent == 0 and site.origin != NoIndexNode ? site.origin : node
    }

    // Returns the depth in namespace, in its own layer stack, of the prim with the arc to the first of
    // the classes that lead to `node`.
    mtd const hierarchyDepth(node: u32)->u64
    {
        let nodes   = ref .index.nodes
        let below   = nodes[node].below
        var current = nodes[node].parent
        while isClassArc(nodes[current].kind) and nodes[current].below == below
        {
            current = nodes[current].kind == .Specialize ? 0 : nodes[current].parent
        }

        if current == 0
        {
            return 0
        }

        let depth = pathDepth(nodes[nodes[current].parent].path)
        return depth - Math.min(depth, cast(u64, nodes[current].below))
    }

    // Compares the places of two arcs: those outside of any specialized site, then those inside of
    // each one.
    mtd const comparePlaces(a, b: u32)->s32
    {
        // The sites that the prim itself specializes are already under the root, in their own order.
        let isOwnA = .index.nodes[a].parent == 0 and .index.nodes[a].kind == .Specialize
        let isOwnB = .index.nodes[b].parent == 0 and .index.nodes[b].kind == .Specialize
        let outer  = isOwnA ? a : .containers[a]
        let other  = isOwnB ? b : .containers[b]
        if outer == other or (isOwnA and isOwnB)
        {
            return .ranks[a] <=> .ranks[b]
        }

        if outer == NoIndexNode or other == NoIndexNode
        {
            return outer == NoIndexNode ? -1 : 1
        }

        return .compareSpecialized(outer, other)
    }
}

impl PrimIndex
{
    // Returns the nodes from the root to `node`.
    private mtd const chainOf(node: u32)->Array!{u32}
    {
        var result: #returntype
        var current = node
        while current != NoIndexNode
        {
            result.add(current)
            current = .nodes[current].parent
        }

        Slice.reverse(result.toSlice())
        return result
    }

    // Compares the strength of two sites of the tree. The result is negative when `a` is stronger.
    private mtd const compareNodes(a, b: u32)->s32
    {
        let chainA = .chainOf(a)
        let chainB = .chainOf(b)
        for index in Math.min(chainA.count, chainB.count) where chainA[index] != chainB[index]
        {
            return .compareSiblings(chainA[index], chainB[index])
        }

        return chainA.count <=> chainB.count
    }

    private mtd const compareSiblings(a, b: u32)->s32
    {
        let left  = ref .nodes[a]
        let right = ref .nodes[b]
        if left.kind != right.kind
        {
            return cast(u8, left.kind) <=> cast(u8, right.kind)
        }

        // An arc of the prim itself is stronger than those of the prims around it.
        if left.below != right.below
        {
            return left.below <=> right.below
        }

        if left.origin != right.origin
        {
            if left.origin == NoIndexNode or right.origin == NoIndexNode
            {
                return left.origin == NoIndexNode ? -1 : 1
            }

            return .compareNodes(left.origin, right.origin)
        }

        return left.sibling != right.sibling ? left.sibling <=> right.sibling : a <=> b
    }

    // Returns the nodes from the strongest to the weakest.
    //
    // The specialized sites are weaker than everything else, wherever their arcs are, each one with
    // what it brings.
    mtd const strengthOrder()->Array!{u32}
    {
        var walk = SiteWalk{index: me}
        if .nodes.count == 1
        {
            walk.order.add(0)
            return walk.order
        }

        walk.children.resize(.nodes.count)
        for ref node, index in .nodes where node.parent != NoIndexNode
        {
            walk.children[node.parent].add(cast(u32, index))
        }

        for ref children in walk.children where children.count > 1
        {
            children.sort(func|me|(a, b) => me.compareSiblings(a, b))
        }

        walk.visit(0)
        var specialized: Array!{u32}
        for ref node, index in .nodes where node.kind == .Specialize
        {
            if walk.ranks.isEmpty()
            {
                walk.rankSites()
            }

            // One that comes back to a site around it has no strict place: the first that fits is
            // the one OpenUSD gives it.
            let site  = cast(u32, index)
            var place = 0_u64
            while place < specialized.count and walk.compareSpecialized(site, specialized[place]) >= 0
            {
                place += 1
            }

            specialized.insertAt(place, site)
        }

        for site in specialized
        {
            walk.visit(site)
        }

        return walk.order
    }

    // Returns the nodes that bring opinions, from the strongest to the weakest.
    mtd const contributors()->Array!{u32}
    {
        var result: #returntype
        for position in .strengthOrder() where not .nodes[position].specs.isEmpty()
        {
            result.add(position)
        }

        return result
    }

    // Reports whether an arc already leads to `path` in `stack`.
    private mtd const contains(stack: u32, path: string)->bool
    {
        for ref node in .nodes where node.stack == stack and not node.isVariant and node.path == path
        {
            return true
        }

        for ref site in .emptySites where site.stack == stack and site.path == path
        {
            return true
        }

        return .outer and .outer.contains(stack, path)
    }

    // Reports whether a site and `path` in `stack` are one inside the other, for the node `from`
    // or one it comes from. An arc between them would never end.
    private mtd const isCycle(from, stack: u32, path: string)->bool
    {
        var current = from
        while current != NoIndexNode
        {
            let node = ref .nodes[current]
            if node.stack == stack and (isPathPrefix(node.path, path) or isPathPrefix(path, node.path))
            {
                return true
            }

            current = node.parent
        }

        return .outer and .outer.isCycle(.outerNode, stack, path)
    }
}

// The target of a reference or a payload, as list edits compare it.
private struct ArcTarget
{
    asset:      String     // Relative to the document, empty for the same layer stack.
    primPath:   String
    offset:     LayerOffset
    stackLayer: u32     // Layer of the stack that authored it.
}

// Finds the sites that contribute to each prim, following the composition arcs.
#[Swag.NoCopy]
struct Indexer
{
    layers:     *LayerSet
    maps:       Array!{NamespaceMap}
    indices:    Array!{PrimIndex}           // Indices of the prims around the targets of the arcs.
    known:      HashTable!{String, u32}     // Index of a site in `indices`.
    cycleNodes: u64                         // Sites of the indices that are not in `known`.
    extraRules: u64                         // Rules of `maps` past the usual ones.
    pending:    Array!{String}              // Sites whose index is being built.
    cycles:     u64                         // Arcs refused because they come back to a pending site.
    nodeCount:  u64                         // Nodes made so far.
    choices:    Array!{VariantChoice}       // Variants met in the sets that only choose materials.
    forced:     VariantChoice               // Variant to select in the sets of that name, whatever is authored. None when it is empty.

    private scopes: HashTable!{String, VariantChanges}     // What the sets met so far change.
}

// The identity, in every table of maps.
private const IdentityMap = 0_u32

impl Indexer
{
    func create(layers: *LayerSet)->Indexer
    {
        var result = Indexer{layers: layers}
        result.maps.add(NamespaceMap.identity())
        return result
    }

    private mtd addMap(map: NamespaceMap)->u32 fail
    {
        // The usual map has two rules. Those of many relocates are what takes memory.
        .extraRules += map.pairs.count > 2 ? map.pairs.count - 2 : 0
        if .extraRules / 16 > .layers.limits.maxPrims
        {
            fail limitError("USD relocates apply to too many sites, with % namespace rules", .extraRules)
        }

        .maps.add(map)
        return cast(u32, .maps.count - 1)
    }

    // Returns the index of the root prim of `stack`.
    mtd const rootIndex(stack: u32)->PrimIndex
    {
        var node: IndexNode
        node.stack   = stack
        node.path    = "/"
        node.specs   = .layers.rootSpecs(stack)
        node.pending = .Done

        var result: #returntype
        result.nodes.add(#move node)
        return result
    }

    // Returns the sites that contribute to the child `name` through the arcs of its parent.
    //
    // With `keepsClasses`, the index is for a prim that an arc leads to: the classes without
    // opinions stay, because the referencing layer stacks can have some.
    mtd const descend(parent: *const PrimIndex, name: string, keepsClasses = false)->PrimIndex
    {
        var specs:     Array!{Array!{SiteSpec}}
        var isKept:    Array!{bool}
        var isMoved:   Array!{bool}     // Whether something moves to the child of the site, or of one around it.
        var isDropped: Array!{bool}
        isDropped.resize(parent.nodes.count)
        specs.resize(parent.nodes.count)
        isKept.resize(parent.nodes.count)
        isMoved.resize(parent.nodes.count)
        for ref node, index in parent.nodes
        {
            // What moves to a path replaces what the arcs of its parent bring there.
            let relocates = ref .layers.stacks[node.stack].relocates
            let isBrought = index != 0 and (isMoved[node.parent] or (node.origin != NoIndexNode and isMoved[node.origin]))
            isMoved[index] = isBrought
            if not isBrought and not node.isVariant and not relocates.isEmpty()
            {
                let path = childPath(node.path, name)
                isMoved[index] = relocates.sourceOf(path).count != 0
            }

            if isBrought
            {
                isDropped[index] = true
                continue
            }

            isKept[index] = relocates.canBring(childPath(node.path, name))
            if parent.isShared.isEmpty() or parent.isShared[index]
            {
                specs[index] = .layers.childSpecs(node.stack, node.specs.toSlice(), name)
            }
        }

        // A site without opinions only stays to hold the ones that depend on it.
        for step in parent.nodes.count
        {
            let index = parent.nodes.count - 1 - step
            let node  = ref parent.nodes[index]
            if isDropped[index]
            {
                continue
            }

            isKept[index] = isKept[index] or index == 0 or node.hasClips or not specs[index].isEmpty()
            isKept[index] = isKept[index] or
                            (keepsClasses and
                             not node.isImplied and
                             (node.kind == .Specialize or (node.kind == .Inherit and node.stack == parent.nodes[0].stack)))
            if isKept[index] and index != 0
            {
                isKept[node.parent] = true
                if node.origin != NoIndexNode
                {
                    isKept[node.origin] = true
                }
            }
        }

        var result: #returntype
        var images: Array!{u32}
        for ref node, index in parent.nodes
        {
            images.add(cast(u32, result.nodes.count))
            if not isKept[index]
            {
                continue
            }

            var child: IndexNode
            child.kind      = node.kind
            child.parent    = index == 0 ? NoIndexNode : images[node.parent]
            child.origin    = node.origin == NoIndexNode ? NoIndexNode : images[node.origin]
            child.sibling   = node.sibling
            child.below     = node.below + 1
            child.joined    = node.joined + 1
            child.depth     = node.depth
            child.stack     = node.stack
            child.path      = childPath(node.path, name)
            child.map       = node.map
            child.rootMap   = node.rootMap
            child.offset    = node.offset
            child.specs     = #move specs[index]
            child.isImplied = node.isImplied
            child.isVariant = node.isVariant
            child.hasClips  = node.hasClips
            result.nodes.add(#move child)
        }

        return result
    }

    // Returns the index, in `indices`, of the prim `path` of `stack`, or `NoIndexNode` when it
    // depends on itself. With `isUnique`, no arc adds a site that the index already has.
    private mtd indexOf(stack: u32, path: string, isUnique = false)->u32 fail
    {
        let key = Format.toString("%:%:%", stack, isUnique ? 1 : 0, path)
        if let known = .known.tryFind(key)
        {
            return known.value
        }

        if .pending.contains(key)
        {
            .cycles += 1
            return NoIndexNode
        }

        if .pending.count >= MaxIndexNesting
        {
            fail limitError("USD prim <%> depends on too many others", path)
        }

        .pending.add(key)
        defer .pending.removeBack()

        let cycles = .cycles
        var index: PrimIndex
        if path == "/"
        {
            index = .rootIndex(stack)
        }
        else
        {
            // Arcs that lead into each other can make a path longer each time around.
            if pathDepth(path) > .layers.limits.maxDepth
            {
                fail limitError("USD arcs lead to a prim nested more than % levels deep", .layers.limits.maxDepth)
            }

            let parent = try .indexOf(stack, parentPath(path), isUnique: isUnique)
            if parent == NoIndexNode
            {
                return NoIndexNode
            }

            index = .descend(ref .indices[parent], pathName(path), keepsClasses: true)
            index.isUnique = isUnique
            try .evaluate(ref index)
        }

        // An index that a cycle cut short depends on the prim that asked for it.
        let result = cast(u32, .indices.count)
        .indices.add(#move index)
        if .cycles == cycles
        {
            .known.add(key, result)
        }
        else
        {
            .cycleNodes += .indices[result].nodes.count
            if .cycleNodes > MaxCycleNodes
            {
                fail limitError("USD prim <%> is in too many arcs that lead back to where they start", path)
            }
        }

        return result
    }

    // Follows every arc authored at the sites of `index`, and at the ones they lead to.
    mtd evaluate(index: *PrimIndex) fail
        where ends index.isShared
        where ends index.nodes
    {
        for
        {
            try .followArcs(index)
            if not try .addVariant(index)
            {
                break
            }
        }

        .findShared(index)
        .nodeCount += index.nodes.count
        if .nodeCount / 16 > .layers.limits.maxPrims
        {
            fail limitError("USD composition has more than % sites", .nodeCount)
        }
    }

    // Follows the arcs of `index` that do not depend on the selection of a variant.
    private mtd followArcs(index: *PrimIndex) fail
    {
        for
        {
            if try .expandNext(index)
            {
                continue
            }

            let count = index.nodes.count
            try .implyClasses(index)
            if index.nodes.count == count
            {
                break
            }
        }
    }

    // Tells the nodes that an instance shares: the ones that its own arcs lead to.
    private mtd const findShared(index: *PrimIndex)
    {
        // Most prims do not name the flag, which spares ordering the sites.
        var isNamed = false
        for ref node in index.nodes
        {
            for ref spec in node.specs where not isNamed
            {
                isNamed = .primOf(node.stack, deref spec).field("instanceable") != null
            }
        }

        if not isNamed or not .isInstanceable(index)
        {
            return
        }

        var hasContent = false
        for ref node in index.nodes
        {
            let isShared = node.kind != .Root and (node.below == 0 or index.isShared[node.parent])
            index.isShared.add(isShared)
            hasContent = hasContent or (isShared and not node.specs.isEmpty())
        }

        if not hasContent
        {
            index.isShared.clear()
        }
    }

    // Returns the strongest opinion about whether the prim can share its content.
    private mtd const isInstanceable(index: *const PrimIndex)->bool
    {
        for position in index.strengthOrder()
        {
            let node = ref index.nodes[position]
            for ref spec in node.specs
            {
                let flag = .primOf(node.stack, deref spec).field("instanceable")
                if flag and flag.type == .Bool
                {
                    return flag.number(0) != 0
                }
            }
        }

        return false
    }

    private mtd const primOf(stack: u32, spec: SiteSpec)->*const Prim
    {
        return ref .layers.layer(.layers.stacks[stack].layers[spec.stackLayer].layer).prims[spec.prim]
    }

    // Returns the list that the layers of a site compose for the field `pick` returns.
    private mtd const siteList(node: IndexNode, pick: func(*const Prim)->*const ListOp!{String})->Array!{String}
    {
        var result: #returntype
        for index in node.specs.count
        {
            let spec = node.specs[node.specs.count - 1 - index]
            applyListOp(ref result, deref pick(.primOf(node.stack, spec)))
        }

        return result
    }

    // Returns the references or the payloads of a site, strongest first.
    private mtd siteTargets(node: IndexNode, kind: ArcKind)->Array!{ArcTarget}
    {
        var targets: HashTable!{String, ArcTarget}
        var keys:    Array!{String}
        for index in node.specs.count
        {
            let spec = node.specs[node.specs.count - 1 - index]
            let prim = .primOf(node.stack, spec)
            let op   = kind == .Reference ? ref prim.references : ref prim.payloads
            if op.isEmpty()
            {
                continue
            }

            let layers    = .layers
            let layer     = layers.stacks[node.stack].layers[spec.stackLayer].layer
            let variables = layers.stacks[node.stack].variables
            let toKeys    = func|ref targets, layers, layer, variables, spec|(items: Array!{Reference})->Array!{String}
            {
                var result: Array!{String}
                for ref item in items
                {
                    let asset = layers.assetPath(item.asset, variables, layer)
                    if asset.isEmpty() and not item.asset.isEmpty()
                    {
                        continue
                    }

                    let key = Format.toString("%\n%\n%\n%", asset, item.primPath, item.offset.offset, item.offset.scale)
                    targets.add(key, ArcTarget{asset, item.primPath, item.offset, spec.stackLayer})
                    result.add(key)
                }

                return result
            }

            var edit: ListOp!{String}
            edit.isExplicit = op.isExplicit
            edit.explicit   = toKeys(op.explicit)
            edit.added      = toKeys(op.added)
            edit.prepended  = toKeys(op.prepended)
            edit.appended   = toKeys(op.appended)
            edit.deleted    = toKeys(op.deleted)
            edit.ordered    = toKeys(op.ordered)
            applyListOp(ref keys, edit)
        }

        var result: #returntype
        for ref key in keys
        {
            result.add(targets[deref key])
        }

        return result
    }

    private func nextStage(stage: ArcStage)->ArcStage
    {
        switch stage
        {
        case .Relocates:          return .References
        case .References:         return .Inherits
        case .Inherits:           return .Specializes
        case .Specializes, .Done: return .Done
        }
    }

    // Follows the arcs of the earliest stage left on any site, and returns whether there was one.
    private mtd expandNext(index: *PrimIndex)->bool fail
    {
        for stage in [ArcStage.Relocates, .References, .Inherits, .Specializes]
        {
            for node in index.nodes.count where index.nodes[node].pending == stage
            {
                index.nodes[node].pending = nextStage(stage)
                if stage == .Relocates or not index.nodes[node].specs.isEmpty()
                {
                    try .expand(index, cast(u32, node), stage)
                }

                return true
            }
        }

        return false
    }

    // Adds the sites that the arcs of `node` lead to.
    private mtd expand(index: *PrimIndex, node: u32, stage: ArcStage) fail
    {
        switch stage
        {
        case .Relocates:
            let site   = index.nodes[node]
            let source = site.isVariant ? "" : .layers.stacks[site.stack].relocates.sourceOf(site.path)
            if source.count and not (index.isUnique and index.contains(site.stack, source))
            {
                // The arcs around the source already bring its paths to those of the target.
                discard try .addSite(index, IndexNode{kind: .Relocate, parent: node, stack: site.stack, path: source}, withAncestors: true)
            }

        case .References:
            for kind in [ArcKind.Reference, ArcKind.Payload]
            {
                let targets = .siteTargets(index.nodes[node], kind)
                for ref target, order in targets
                {
                    try .addReference(index, node, kind, deref target, cast(u32, order))
                }
            }

        case .Inherits:
            let paths = .siteList(index.nodes[node], func(prim) => ref prim.inherits)
            for ref path, order in paths
            {
                try .addClass(index, node, .Inherit, deref path, cast(u32, order))
            }

        case .Specializes:
            let paths = .siteList(index.nodes[node], func(prim) => ref prim.specializes)
            for ref path, order in paths
            {
                try .addClass(index, node, .Specialize, deref path, cast(u32, order))
            }

        case .Done:
            break
        }
    }

    // Follows a reference or a payload of `node`.
    private mtd addReference(index: *PrimIndex, node: u32, kind: ArcKind, target: ArcTarget, sibling: u32) fail
    {
        let outer = index.nodes[node].stack
        let from  = index.nodes[node].path
        var stack = outer
        if not target.asset.isEmpty()
        {
            let layer = try .layers.load(target.asset)
            if layer == NoLayer
            {
                return
            }

            stack = try .layers.stackOf(layer, .layers.stacks[outer].variables)
        }

        // The default prim is the one that the strongest layer of the stack names.
        let root     = .layers.layer(.layers.stacks[stack].layers[0].layer)
        let location = target.asset.isEmpty() ? root.identifier : target.asset
        var path     = target.primPath
        if path.isEmpty()
        {
            let name = root.field("defaultPrim")
            if not name or name.text().count == 0
            {
                .layers.report("layer \"%\": it has no default prim for the reference of <%>", location, from)
                return
            }

            path = Utf8.startsWith(name.text(), "/") ? String.from(name.text()) : childPath("/", name.text())
        }

        if not isPrimPath(path, .layers.limits.maxDepth)
        {
            .layers.report("layer \"%\": <%> refers to the invalid path <%>", location, from, path)
            return
        }

        if index.isCycle(node, stack, path)
        {
            .layers.report("layer \"%\": <%> and <%> refer to each other", location, from, path)
            return
        }

        if .layers.stacks[stack].relocates.isMoved(path)
        {
            .layers.report("layer \"%\": <%> refers to <%>, which is relocated", location, from, path)
            return
        }

        if index.isUnique and index.contains(stack, path)
        {
            return
        }

        // Inside a layer stack every path means something on both sides, and the offsets of its layers
        // already apply to the target.
        let source = .layers.stacks[outer].layers[target.stackLayer]
        var map    = NamespaceMap.ofPair(path, from)
        var offset = validOffset(target.offset)
        if target.asset.isEmpty()
        {
            map = map.withRootIdentity()
        }
        else
        {
            offset = .layers.arcOffset(offset, source, stack)
        }

        var site: IndexNode
        site.kind    = kind
        site.parent  = node
        site.sibling = sibling
        site.stack   = stack
        site.path    = path
        site.map     = try .addMap(map)
        site.offset  = offset
        if not try .addSite(index, site, withAncestors: true)
        {
            .layers.report("layer \"%\": it has no prim <%> for the reference of <%>", location, path, from)
        }
    }

    // Follows an inherit or a specialize arc of `node`. Its target does not need to exist.
    private mtd addClass(index: *PrimIndex, node: u32, kind: ArcKind, path: string, sibling: u32) fail
    {
        let stack = index.nodes[node].stack
        let from  = index.nodes[node].path
        if not isPrimPath(path, .layers.limits.maxDepth) or index.isCycle(node, stack, path)
        {
            .layers.report("prim <%> cannot inherit from <%>", from, path)
            return
        }

        if .layers.stacks[stack].relocates.isMoved(path)
        {
            .layers.report("prim <%> inherits from <%>, which is relocated", from, path)
            return
        }

        if index.contains(stack, path)
        {
            return
        }

        var site: IndexNode
        site.kind    = kind
        site.parent  = node
        site.sibling = sibling
        site.stack   = stack
        site.path    = path
        site.map     = try .addMap(NamespaceMap.ofPair(path, from).withRootIdentity())
        discard try .addSite(index, site, withAncestors: true)
    }

    // Adds `site` below its parent and returns whether any layer has an opinion about it.
    //
    // `site.offset` is the one of its arc. With `withAncestors`, the site brings the ones that
    // contribute to it through the arcs of the prims around it.
    private mtd addSite(index: *PrimIndex, site: IndexNode, withAncestors: bool)->bool fail
    {
        let isUnique   = index.isUnique or isClassArc(site.kind)
        let parentSite = try .indexOf(site.stack, withAncestors ? parentPath(site.path) : "/", isUnique: isUnique)
        if parentSite == NoIndexNode
        {
            .layers.report("prim <%> depends on itself", site.path)
            return true
        }

        var branch: PrimIndex
        if withAncestors
        {
            branch = .descend(ref .indices[parentSite], pathName(site.path), keepsClasses: true)
            if site.kind == .Relocate
            {
                branch.nodes[0].specs.clear()
            }

            // The arcs of a prim with ancestors are followed before the other ones of this index.
            if parentPath(site.path) != "/"
            {
                branch.outer     = index
                branch.outerNode = site.parent
                branch.isUnique  = isUnique
                branch.nesting   = index.nesting + 1
                if branch.nesting > MaxArcDepth
                {
                    fail limitError("USD prim <%> has too many nested arcs", site.path)
                }

                try .followArcs(ref branch)
            }
        }
        else
        {
            branch.nodes.add(IndexNode{stack: site.stack, path: site.path})
            branch.nodes[0].specs = .findSpecs(site.stack, site.path)
        }

        var hasOpinions = false
        for ref node in branch.nodes where not node.specs.isEmpty()
        {
            hasOpinions = true
        }

        // A class without opinions can still have some in the referencing layer stacks, and a site
        // without any still moves the children that the other ones give.
        let isEmpty = not hasOpinions and branch.nodes.count == 1
        if isEmpty and
           not isClassArc(site.kind) and
           not .layers.stacks[site.stack].relocates.isConcerned(site.path)
        {
            index.emptySites.add(EmptySite{site.stack, site.path})
            return false
        }

        let first = cast(u32, index.nodes.count)
        if index.nodes.count + branch.nodes.count > MaxIndexNodes or index.nodes[site.parent].depth >= MaxArcDepth
        {
            fail limitError("USD prim <%> has too many composition arcs", index.nodes[0].path)
        }

        for order in branch.nodes.count
        {
            var node = branch.nodes[order]
            if order == 0
            {
                node.kind    = site.kind
                node.parent  = site.parent
                node.origin  = site.origin
                node.sibling = site.sibling
                node.below   = site.below
                node.map     = site.map
                node.offset  = site.offset
            }
            else
            {
                node.parent += first
                node.origin += node.origin == NoIndexNode ? 0 : first
                node.offset = composeOffsets(site.offset, node.offset)
            }

            let parent = ref index.nodes[node.parent]
            if order == 0 and node.kind != .Relocate
            {
                let outer = ref .layers.stacks[parent.stack].relocates
                if not outer.isEmpty()
                {
                    node.map = try .addMap(outer.follow(.maps[node.map], parent.path))
                }
            }

            let map = NamespaceMap.compose(.maps[parent.rootMap], .maps[node.map])
            node.joined  = 0
            node.offset  = composeOffsets(index.nodes[site.parent].offset, node.offset)
            node.depth   = parent.depth + 1
            node.rootMap = try .addMap(map)
            index.nodes.add(#move node)
        }

        return hasOpinions
    }

    // Returns the specifications of the prim `path` of `stack`, without following any arc.
    private mtd const findSpecs(stack: u32, path: string)->Array!{SiteSpec}
    {
        var result = .layers.rootSpecs(stack)
        var start  = 1_u64
        for end in 1 until path.count + 1
        {
            if end == path.count or path[end] == '/'
            {
                result = .layers.childSpecs(stack, result.toSlice(), path[start until end])
                start  = end + 1
            }
        }

        return result
    }

    // Carries the classes of a referenced layer stack to the referencing ones, so that a scene can
    // edit every instance of an asset through the class it inherits from.
    private mtd implyClasses(index: *PrimIndex) fail
    {
        var node = 0_u32
        while node < index.nodes.count
        {
            defer node += 1
            let class = index.nodes[node]
            if class.isImplied or not isClassArc(class.kind)
            {
                continue
            }

            // Classes that inherit from each other move as a whole from the site that inherits the first.
            var start = class.parent
            while isClassArc(index.nodes[start].kind) and index.nodes[start].below == class.below
            {
                start = index.nodes[start].parent
            }

            if index.nodes[start].kind == .Root
            {
                continue
            }

            index.nodes[node].isImplied = true
            var parent = index.nodes[start].parent
            if class.parent != start
            {
                parent = NoIndexNode
                for ref image, order in index.nodes where image.origin == class.parent
                {
                    parent = cast(u32, order)
                }

                if parent == NoIndexNode
                {
                    continue
                }
            }

            let transfer = .maps[index.nodes[start].map].withRootIdentity()
            let path     = transfer.translate(class.path)
            let stack    = index.nodes[parent].stack
            if path.isEmpty() or path == "/" or index.isCycle(parent, stack, path)
            {
                continue
            }

            var isPresent = false
            for ref other in index.nodes
                where other.parent == parent and
                      other.kind == class.kind and
                      other.stack == stack and
                      other.path == path
            {
                isPresent = true
            }

            if isPresent or (index.isUnique or not (stack == class.stack and path == class.path)) and index.contains(stack, path)
            {
                continue
            }

            let map = NamespaceMap.compose(transfer, NamespaceMap.compose(.maps[class.map], transfer.inverse()))
            var site: IndexNode
            site.kind    = class.kind
            site.parent  = parent
            site.origin  = node
            site.sibling = class.sibling
            site.below   = 0
            site.stack   = stack
            site.path    = path
            site.map     = try .addMap(map.withRootIdentity())

            // The class may be the same site, reached through an arc inside the layer stack. Its
            // opinions count once, but it still has to reach the stacks further out.
            let image = index.nodes.count
            discard try .addSite(index, site, withAncestors: path != class.path or stack != class.stack)
            if stack == class.stack and path == class.path
            {
                index.nodes[image].specs.clear()
            }
        }
    }

    // Adds the content of the strongest variant that is selected and not there yet.
    private mtd addVariant(index: *PrimIndex)->bool fail
    {
        var order: Array!{u32}
        for node in index.nodes.count where not index.nodes[node].specs.isEmpty()
        {
            // Most prims have no variant, which spares ordering the sites.
            for ref spec in index.nodes[node].specs
            {
                if not .primOf(index.nodes[node].stack, deref spec).variantSetNames.isEmpty()
                {
                    order = index.strengthOrder()
                    break
                }
            }

            if not order.isEmpty()
            {
                break
            }
        }

        for node in order
        {
            let sets = .siteList(index.nodes[node], func(prim) => ref prim.variantSetNames)
            for ref set, sibling in sets
            {
                var isPresent = false
                for ref other in index.nodes
                    where other.parent == node and
                          other.kind == .Variant and
                          other.below == 0 and
                          other.variantSet == deref set
                {
                    isPresent = true
                }

                if isPresent
                {
                    continue
                }

                let selected = .choose(index, order.toSlice(), deref set)
                if selected.isEmpty()
                {
                    continue
                }

                let owner = index.nodes[node]
                var site: IndexNode
                site.kind       = .Variant
                site.parent     = node
                site.sibling    = cast(u32, sibling)
                site.depth      = owner.depth + 1
                site.stack      = owner.stack
                site.path       = owner.path
                site.map        = IdentityMap
                site.rootMap    = owner.rootMap
                site.offset     = owner.offset
                site.specs      = .variantSpecs(owner, deref set, selected)
                site.variantSet = deref set
                site.variant    = selected
                site.isVariant  = true
                if index.nodes.count >= MaxIndexNodes or site.depth > MaxArcDepth
                {
                    fail limitError("USD prim <%> has too many variants", index.nodes[0].path)
                }

                index.nodes.add(#move site)
                return true
            }
        }

        return false
    }

    // Returns the variant to use for `set`, and lists its variants when they are material ones.
    private mtd choose(index: *const PrimIndex, order: [..] const u32, set: string)->String
    {
        let selected = .selectionOf(index, order, set)
        if .forced.variant.count and .forced.variantSet != set
        {
            return selected
        }

        // Every site of the prim that has the set must agree.
        var owners: Array!{*const Prim}
        var isMaterial = true
        for position in order
        {
            let node = ref index.nodes[position]
            for ref spec in node.specs
            {
                let prim = .primOf(node.stack, deref spec)
                for ref candidate, setIndex in prim.variantSets where candidate.name == set
                {
                    owners.add(prim)
                    let layer = .layers.stacks[node.stack].layers[spec.stackLayer].layer
                    let key   = Format.toString("%:%:%", layer, spec.prim, setIndex)
                    if not .scopes.contains(key)
                    {
                        var changes: VariantChanges
                        for ref variant in candidate.variants where variant.prim != NoPrim
                        {
                            readVariantChanges(.layers.layer(layer), variant.prim, ref changes)
                        }

                        .scopes.add(key, changes)
                    }

                    let changes = .scopes[key]
                    isMaterial = isMaterial and changes.bindsMaterials and not changes.changesOther
                }
            }
        }

        if not isMaterial or owners.isEmpty()
        {
            for owner in owners
            {
                for ref candidate in owner.variantSets where candidate.name == set and candidate.variants.count > 1
                {
                    .layers.report("USD variant set \"%\"", set)
                }
            }

            return selected
        }

        for owner in owners
        {
            for ref candidate in owner.variantSets where candidate.name == set
            {
                for ref variant in candidate.variants
                {
                    if .forced.variant.isEmpty()
                    {
                        .addChoice(owner, set, variant.name, selected)
                    }
                    else if .forced.variant == variant.name
                    {
                        return variant.name
                    }
                }
            }
        }

        return selected
    }

    private mtd addChoice(owner: *const Prim, set, variant, selected: string)
    {
        let isDefault = variant == selected and String.toLower(variant) == "default"
        for ref known in .choices where known.variantSet == set and known.variant == variant
        {
            known.isDefault = known.isDefault or isDefault
            return
        }

        if .choices.count == MaxMaterialVariants
        {
            .layers.report("USD material variants beyond the first %", MaxMaterialVariants)
            return
        }

        .choices.add(VariantChoice{set, variant, variantDisplayName(owner, variant), isDefault})
    }

    // Returns the variant that the strongest opinion selects for `set`, empty for none.
    private mtd selectionOf(index: *const PrimIndex, order: [..] const u32, set: string)->String
    {
        for node in order
        {
            for ref spec in index.nodes[node].specs
            {
                let prim = .primOf(index.nodes[node].stack, deref spec)
                for ref selection in prim.variantSelections where selection.variantSet == set
                {
                    // The next opinion counts instead of an expression that is not valid.
                    let stack = ref .layers.stacks[index.nodes[node].stack]
                    var name: String
                    if .layers.evaluate(selection.variant, stack.variables, stack.layers[spec.stackLayer].layer, ref name)
                    {
                        return name
                    }
                }
            }
        }

        return {}
    }

    // Returns the content of a variant of the site `owner` in each layer that has one.
    private mtd const variantSpecs(owner: IndexNode, set, variant: string)->Array!{SiteSpec}
    {
        var result: #returntype
        for ref spec in owner.specs
        {
            for ref candidate in .primOf(owner.stack, deref spec).variantSets where candidate.name == set
            {
                for ref content in candidate.variants where content.name == variant and content.prim != NoPrim
                {
                    result.add(SiteSpec{spec.stackLayer, content.prim})
                }
            }
        }

        return result
    }
}

// Returns the number of levels of the absolute path of a prim.
private func pathDepth(path: string)->u64
{
    var result = 0_u64
    for character in path where character == '/'
    {
        result += 1
    }

    return result
}

// Reports whether `path` is the absolute path of a prim, of at most `maxDepth` levels.
func isPrimPath(path: string, maxDepth: u32)->bool
{
    if path.count < 2 or path[0] != '/' or path[path.count - 1] == '/'
    {
        return false
    }

    var depth = 0_u32
    for character, index in path
    {
        switch character
        {
        case '/':
            depth += 1
            if index != 0 and path[index - 1] == '/'
            {
                return false
            }

        case '.', '{', '[', '<':
            return false

        default:
            continue
        }
    }

    return depth <= maxDepth
}
