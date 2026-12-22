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

impl NamespaceMap
{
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
