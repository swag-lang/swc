#global #[Swag.StrictSafety]
#global namespace Usd

using Core

// One rule of a namespace map: what is at `source` or below is found at `target`.
struct PathPair
{
    source: String
    target: String
}

// Maps the paths of a layer stack to those of the stage that a composition arc brings it to.
//
// A path no rule covers has no image: a reference hides everything outside of its target prim.
struct NamespaceMap
{
    pairs: Array!{PathPair}
}

// Reports whether the prim or property path `path` is `prefix` or below it.
func isPathPrefix(prefix, path: string)->bool
{
    if prefix == "/"
    {
        return true
    }

    if not Utf8.startsWith(path, prefix)
    {
        return false
    }

    return path.count == prefix.count or path[prefix.count] == '/' or path[prefix.count] == '.'
}

// Returns the path of the prim enclosing the prim `path`.
func parentPath(path: string)->string
{
    var end = path.count
    while end > 1 and path[end - 1] != '/'
    {
        end -= 1
    }

    return end <= 1 ? "/" : path[until end - 1]
}

// Returns the name of the prim `path`, empty for the root.
func pathName(path: string)->string
{
    var start = path.count
    while start > 0 and path[start - 1] != '/'
    {
        start -= 1
    }

    return path[start until path.count]
}

// Returns the path of the child `name` of the prim `path`.
func childPath(path, name: string)->String
{
    return path == "/" ? String.join("/", name) : String.join(path, "/", name)
}

private const MaxScannedPairs = 32

// Finds the rules of a map with many of them.
private struct MapLookup
{
    #[Swag.View]
    map:      *const NamespaceMap
    bySource: HashTable!{String, u32}
    byTarget: HashTable!{String, u32}
}

private impl MapLookup
{
    func create(map: *const NamespaceMap)->MapLookup
    {
        var result = MapLookup{map: map}
        for ref pair, index in map.pairs
        {
            result.bySource.add(pair.source, cast(u32, index))
            result.byTarget.add(pair.target, cast(u32, index))
        }

        return result
    }

    // Returns the longest path of `table` that is `path` or above it, empty when there is none.
    func closest(table: *const HashTable!{String, u32}, path: string)->string
    {
        var ancestor = path
        while ancestor != "/" and not table.contains(ancestor)
        {
            ancestor = parentPath(ancestor)
        }

        return table.contains(ancestor) ? ancestor : ""
    }

    // Does what `NamespaceMap.translate` does for the path of a prim.
    mtd const translate(path: string)->String
    {
        let source = closest(ref .bySource, path)
        if not source.count
        {
            return {}
        }

        let rule   = ref .map.pairs[.bySource.getOrDefault(source, 0_u32)]
        let result = NamespaceMap.ofPair(rule.source, rule.target).translate(path)
        return closest(ref .byTarget, result).count > rule.target.count ? String{} : result
    }
}

impl NamespaceMap
{
    // Does what `compose` does, without comparing each rule to all the others.
    private func composeLarge(outer, inner: NamespaceMap)->NamespaceMap
    {
        let forward = MapLookup.create(ref outer)
        let inverse = inner.inverse()
        let back    = MapLookup.create(ref inverse)
        var pairs: Array!{PathPair}
        for ref pair in inner.pairs
        {
            pairs.add(PathPair{pair.source, forward.translate(pair.target)})
        }

        for ref pair in outer.pairs
        {
            pairs.add(PathPair{back.translate(pair.source), pair.target})
        }

        var result: #returntype
        var known:  HashSet!{String}
        for ref pair in pairs
            where not pair.source.isEmpty() and
                  not pair.target.isEmpty() and
                  not known.contains(pair.source)
        {
            known.add(pair.source)
            result.pairs.add(deref pair)
        }

        return result
    }

    func ofPair(source, target: string)->NamespaceMap
    {
        var result: #returntype
        result.pairs.add(PathPair{source, target})
        return result
    }

    func identity()->NamespaceMap => ofPair("/", "/")

    private mtd addPair(source, target: string)
    {
        for ref pair in .pairs where pair.source == source
        {
            return
        }

        .pairs.add(PathPair{source, target})
    }

    // Returns this map completed so that a path outside of its rules is its own image.
    //
    // That is how the classes of a referenced layer meet the ones of the same path that the
    // referencing layer defines.
    mtd const withRootIdentity()->NamespaceMap
    {
        var result: NamespaceMap = deref me
        result.addPair("/", "/")
        return result
    }

    mtd const inverse()->NamespaceMap
    {
        var result: #returntype
        for ref pair in .pairs
        {
            result.addPair(pair.target, pair.source)
        }

        return result
    }

    // Returns the image of `path`, empty when it has none.
    mtd const translate(path: string)->String
    {
        var best      = Swag.U64.Max
        var bestCount = 0_u64
        for ref pair, index in .pairs where pair.source.count > bestCount and isPathPrefix(pair.source, path)
        {
            best      = index
            bestCount = pair.source.count
        }

        if best == Swag.U64.Max
        {
            return {}
        }

        // Both ends are `/` or have no trailing slash, so what follows the source keeps its own.
        let rule   = ref .pairs[best]
        let tail   = rule.source == "/" ? path : path[rule.source.count until path.count]
        var result = rule.target == "/" ? String{} : rule.target
        if tail != "/"
        {
            result += tail
        }

        if result.isEmpty()
        {
            result = "/"
        }

        // A more precise rule may give that image to another path, which hides this one.
        for ref pair in .pairs where pair.target.count > rule.target.count and isPathPrefix(pair.target, result)
        {
            return {}
        }

        return result
    }

    // Returns the map that applies `inner` and then `outer`.
    func compose(outer, inner: NamespaceMap)->NamespaceMap
    {
        if outer.pairs.count + inner.pairs.count > MaxScannedPairs
        {
            return composeLarge(outer, inner)
        }

        var result: #returntype
        for ref pair in inner.pairs
        {
            let target = outer.translate(pair.target)
            if not target.isEmpty()
            {
                result.addPair(pair.source, target)
            }
        }

        let back = inner.inverse()
        for ref pair in outer.pairs
        {
            let source = back.translate(pair.source)
            if not source.isEmpty()
            {
                result.addPair(source, pair.target)
            }
        }

        return result
    }
}
