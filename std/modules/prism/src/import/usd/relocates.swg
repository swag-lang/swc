#global #[Swag.StrictSafety]
#global namespace Usd

using Core

// Prims that a layer stack moves in its own namespace after its references and classes are followed.
//
// What the arcs around a source give it is found at its target, and only the opinions authored at
// the target add to it. Nothing stays at the source.
struct Relocates
{
    pairs:           Array!{PathPair}     // An empty target removes the source.
    bySource:        HashTable!{String, u32}
    byTarget:        HashTable!{String, u32}
    bySourceParent:  HashTable!{String, Array!{u32}}
    byTargetParent:  HashTable!{String, Array!{u32}}
    targetAncestors: HashSet!{String}
    origins:         Array!{String}     // Path of each source before any move.
    byOriginParents: HashTable!{String, Array!{u32}}     // Moves of what is anywhere below a prim.
}

private const MaxChainedMoves = 64

impl Relocates
{
    // Completes `relocates` with a pair of a layer. The first one of a source wins, so the
    // strongest layer comes first. Returns why a pair is not valid by itself, empty when it is.
    mtd add(source, target: string)->string
        where ends .pairs
        where ends .bySource
    {
        if parentPath(source) == "/"
        {
            return "a root prim cannot move"
        }

        if target.count and (isPathPrefix(source, target) or isPathPrefix(target, source))
        {
            return "its target is itself, a parent or a child"
        }

        if not .bySource.contains(source)
        {
            .bySource.add(source, cast(u32, .pairs.count))
            .pairs.add(PathPair{source, target})
        }

        return ""
    }

    // Drops the pairs that conflict with other ones, and returns them. The other pairs are ready.
    mtd finish()->Array!{PathPair}
        where ends .byOriginParents
        where ends .bySource
        where ends .bySourceParent
        where ends .byTarget
        where ends .byTargetParent
        where ends .origins
        where ends .pairs
        where ends .targetAncestors
    {
        var dropped: #returntype
        var kept:    Array!{PathPair}
        var targets: HashTable!{String, u32}     // Pairs with the same target.
        for ref pair in .pairs where not pair.target.isEmpty()
        {
            targets.add(pair.target, targets.getOrDefault(pair.target, 0_u32) + 1, updateValue: true)
        }

        for ref pair in .pairs
        {
            let isChained  = targets.contains(pair.source) or .bySource.contains(pair.target)
            let isInSource = .hasMovedAncestor(pair.source) or .hasMovedAncestor(pair.target)
            let isShared   = targets.getOrDefault(pair.target, 0_u32) > 1
            if isChained or isInSource or isShared
            {
                dropped.add(deref pair)
            }
            else
            {
                kept.add(deref pair)
            }
        }

        .bySource.clear()
        .pairs = #move kept
        for ref pair, index in .pairs
        {
            let place = cast(u32, index)
            .bySource.add(pair.source, place)
            addTo(ref .bySourceParent, parentPath(pair.source), place)
            if pair.target.isEmpty()
            {
                continue
            }

            .byTarget.add(pair.target, place)
            addTo(ref .byTargetParent, parentPath(pair.target), place)
            var ancestor = parentPath(pair.target)
            while ancestor != "/" and not .targetAncestors.contains(ancestor)
            {
                .targetAncestors.add(ancestor)
                ancestor = parentPath(ancestor)
            }
        }

        for ref pair, index in .pairs
        {
            .origins.add(.originOf(pair.source))
            var ancestor = pair.target.isEmpty() ? "/" : .origins[index].toString()
            while ancestor != "/"
            {
                addTo(ref .byOriginParents, ancestor, cast(u32, index))
                ancestor = parentPath(ancestor)
            }
        }

        return dropped
    }

    // Returns the path that `source` has before the moves of the prims around it.
    private mtd const originOf(source: string)->String
    {
        var result   = String.from(source)
        var ancestor = String.from(parentPath(source))
        for _ in MaxChainedMoves
        {
            while ancestor != "/" and not .sourceOf(ancestor).count
            {
                ancestor = String.from(parentPath(ancestor))
            }

            if ancestor == "/"
            {
                break
            }

            result   = String.join(.sourceOf(ancestor), result[ancestor.count to])
            ancestor = String.from(parentPath(result))
        }

        return result
    }

    private func addTo(table: *HashTable!{String, Array!{u32}}, parent: string, place: u32)
    {
        if let known = table.tryFind(parent)
        {
            known.value.add(place)
            return
        }

        var places: Array!{u32}
        places.add(place)
        table.add(parent, places)
    }

    private mtd const hasMovedAncestor(path: string)->bool
    {
        var ancestor = parentPath(path)
        while ancestor != "/"
        {
            if .bySource.contains(ancestor)
            {
                return true
            }

            ancestor = parentPath(ancestor)
        }

        return false
    }

    mtd const isEmpty()->bool => .pairs.isEmpty()

    // Reports whether the prim `path` is moved or removed, by itself or with a prim around it.
    mtd const isMoved(path: string)->bool
    {
        return not .isEmpty() and (.bySource.contains(path) or .hasMovedAncestor(path))
    }

    // Reports whether the prim `path` can have content although no layer has an opinion about it.
    mtd const canBring(path: string)->bool
    {
        return not .isEmpty() and (.byTarget.contains(path) or .targetAncestors.contains(path))
    }

    // Reports whether what is found below `path` depends on the moves, even without opinions there.
    mtd const isConcerned(path: string)->bool
    {
        return not .isEmpty() and (.canBring(path) or .bySourceParent.contains(path))
    }

    // Returns the source of what is found at `path`, empty when nothing moves there.
    mtd const sourceOf(path: string)->string
    {
        if .isEmpty()
        {
            return ""
        }

        let entry = .byTarget.tryFind(path)
        return entry ? .pairs[entry.value].source.toString() : ""
    }

    // Returns `map`, which leads to the prim `from`, followed by the moves of what is below.
    // The path of a source before the moves is the one that the arc leads to.
    mtd const follow(map: NamespaceMap, from: string)->NamespaceMap
    {
        if .isEmpty()
        {
            return map
        }

        let below = .byOriginParents.tryFind(from)
        if not below
        {
            return map
        }

        var moves = NamespaceMap.identity()
        for pair in below.value
        {
            moves.pairs.add(PathPair{.origins[pair], .pairs[pair].target})
        }

        return NamespaceMap.compose(moves, map)
    }
}
