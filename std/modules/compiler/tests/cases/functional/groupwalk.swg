#global #[Swag.StrictSafety]
#global private

using Core

// Walks a graph where item `i` leads to `links[i]`, and returns the groups in their order, separated by a slash.
func groupsOf(links: [..] const Array!{u32})->String
{
    var walk: GroupWalk!{u32}
    walk.start(links.count)
    var result: String
    for i in cast(u32, links.count) where not walk.isMet(i)
    {
        walk.enter(i, 0)
        while not walk.isOver()
        {
            let visit = walk.current()
            if visit.step != links[visit.item].count
            {
                let next = links[visit.item][visit.step]
                visit.step += 1
                if walk.isMet(next)
                {
                    walk.meet(next)
                }
                else
                {
                    walk.enter(next, 0)
                }

                continue
            }

            let count = walk.leave()
            for _ in count
            {
                result.append(Format.toString("% ", walk.takeMember()).toString())
            }

            if count != 0
            {
                result.append("/ ")
            }
        }
    }

    return result
}

// Tells that an item leads to another one.
struct Edge
{
    from: u32
    goal: u32
}

func linksOf(count: u32, edges: [..] const Edge)->Array!{Array!{u32}}
{
    var result: Array!{Array!{u32}}
    result.resize(count)
    for edge in edges
    {
        result[edge.from].add(edge.goal)
    }

    return result
}

// A group ends after those that it leads to, with the last item met first.
#test
{
    // Two circles, the first leading to the second one, then an item that leads to itself.
    let links = linksOf(6, [{0, 1}, {1, 2}, {1, 3}, {2, 0}, {3, 4}, {4, 3}, {4, 4}, {5, 5}, {5, 0}])
    Swag.require(groupsOf(links.toSlice()) == "4 3 / 2 1 0 / 5 / ")
}

// Two circles that share an item are one group, whatever the order of the links is.
#test
{
    let links = linksOf(3, [{0, 1}, {0, 2}, {1, 0}, {2, 0}])
    Swag.require(groupsOf(links.toSlice()) == "2 1 0 / ")
}

// A long chain takes no stack.
#test
{
    const Length = 200_000_u32
    var walk: GroupWalk!{u32}
    walk.start(Length)
    for i in Length
    {
        walk.enter(i, 0)
    }

    // The last one leads back to the middle.
    walk.meet(Length / 2)
    var alone: u32
    var size:  u32
    while not walk.isOver()
    {
        let count = walk.leave()
        for _ in count
        {
            discard walk.takeMember()
        }

        alone += count == 1 ? 1_u32 : 0
        size  = Math.max(size, count)
    }

    Swag.require(size == Length / 2)
    Swag.require(alone == Length / 2)
}
