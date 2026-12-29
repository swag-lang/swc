#global namespace Maya

using Core

// The placements whose paths end with the same names.
private struct PathSuffix
{
    first:    u32 = Missing
    count:    u32
    split:    bool
    members:  Array!{PathMember}           // Every placement, until a longer path splits them.
    children: HashTable!{string, u32}      // Longer suffixes by the next name up, once split.
}

private struct PathMember
{
    placement: u32
    ancestor:  u32     // The node giving the first name of the suffix.
}

// Resolves the end of a path without visiting every node that shares its last name. A suffix is
// split by the next name up only when a longer path asks for it, and each placement takes part
// once per split, so the work follows the size of the file.
struct PathIndex
{
    private
    {
        leaves:   HashTable!{string, u32}
        suffixes: Array!{PathSuffix}
    }
}

impl PathIndex
{
    mtd const contains(leaf: string)->bool => .leaves.contains(leaf)

    // Starts the index of `leaf`. Every placement with that name has to be given.
    mtd addLeaf(leaf: string, placement: u32)
    {
        var root = .leaves.getOrDefault(leaf, Missing)
        if root == Missing
        {
            root = .createSuffix()
            discard .leaves.add(leaf, root)
        }

        .addMember(root, {placement: placement, ancestor: placement})
    }

    // Records a node made after the index of its name was started.
    mtd add(nodes: [..] const DagNode, placement: u32)
    {
        var suffix = .leaves.getOrDefault(nodes[placement].name, Missing)
        var member = PathMember{placement: placement, ancestor: placement}
        while suffix != Missing
        {
            if not .suffixes[suffix].split
            {
                .addMember(suffix, member)
                return
            }

            .count(suffix, placement)
            member.ancestor = nodes[member.ancestor].parent
            if member.ancestor == Missing
            {
                return
            }

            suffix = .longerSuffix(suffix, nodes[member.ancestor].name)
        }
    }

    // The only placement whose path ends with the names of the relative path `path`.
    mtd find(nodes: [..] const DagNode, path: string)->u32
    {
        var rest   = path
        var split  = Utf8.lastIndexOf(rest, '|')
        var suffix = .leaves.getOrDefault(split == Swag.U64.Max ? rest : rest[split + 1 until], Missing)
        while suffix != Missing
        {
            if .suffixes[suffix].count == 1
            {
                let only = .suffixes[suffix].first
                return pathEndsWith(nodes, only, path) ? only : Missing
            }

            if split == Swag.U64.Max
            {
                break
            }

            .split(nodes, suffix)
            rest  = rest[until split]
            split = Utf8.lastIndexOf(rest, '|')
            let name = split == Swag.U64.Max ? rest : rest[split + 1 until]
            suffix = .suffixes[suffix].children.getOrDefault(name, Missing)
        }

        return Missing
    }

    private mtd split(nodes: [..] const DagNode, suffix: u32)
    {
        if .suffixes[suffix].split
        {
            return
        }

        .suffixes[suffix].split = true
        var members: Array!{PathMember} = #move .suffixes[suffix].members
        for member in members
        {
            let parent = nodes[member.ancestor].parent
            if parent != Missing
            {
                let longer = .longerSuffix(suffix, nodes[parent].name)
                .addMember(longer, {member.placement, parent})
            }
        }
    }

    private mtd longerSuffix(suffix: u32, name: string)->u32
    {
        var longer = .suffixes[suffix].children.getOrDefault(name, Missing)
        if longer == Missing
        {
            longer = .createSuffix()
            discard .suffixes[suffix].children.add(name, longer)
        }

        return longer
    }

    private mtd createSuffix()->u32
    {
        let index = cast(u32, .suffixes.count)
        .suffixes.add({})
        return index
    }

    private mtd count(suffix: u32, placement: u32)
    {
        let entry = ref .suffixes[suffix]
        if entry.count == 0
        {
            entry.first = placement
        }

        entry.count += 1
    }

    private mtd addMember(suffix: u32, member: PathMember)
    {
        .count(suffix, member.placement)
        .suffixes[suffix].members.add(member)
    }
}

// Reports whether the path of `node` ends with the names of the relative path `suffix`.
private func pathEndsWith(nodes: [..] const DagNode, node: u32, suffix: string)->bool
{
    var current = node
    var rest    = suffix
    while current != Missing
    {
        let split = Utf8.lastIndexOf(rest, '|')
        let name  = split == Swag.U64.Max ? rest : rest[split + 1 until]
        if nodes[current].name != name
        {
            return false
        }

        if split == Swag.U64.Max
        {
            return true
        }

        rest    = rest[until split]
        current = nodes[current].parent
    }

    return false
}
