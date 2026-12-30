#global #[Swag.StrictSafety]

/*
--- Part Two ---
The programs explain the situation: they can't get down. Rather, they could get down, if they weren't expending all of their energy trying to keep the tower balanced. Apparently, one program has the wrong weight, and until it's fixed, they're stuck here.

For any program holding a disc, each program standing on that disc forms a sub-tower. Each of those sub-towers are supposed to be the same weight, or the disc itself isn't balanced. The weight of a tower is the sum of the weights of the programs in that tower.

In the example above, this means that for ugml's disc to be balanced, gyxo, ebii, and jptl must all have the same weight, and they do: 61.

However, for tknk to be balanced, each of the programs standing on its disc and all programs above it must each match. This means that the following sums must all be the same:

ugml + (gyxo + ebii + jptl) = 68 + (61 + 61 + 61) = 251
padx + (pbga + havc + qoyq) = 45 + (66 + 66 + 66) = 243
fwft + (ktlj + cntj + xhth) = 72 + (57 + 57 + 57) = 243
As you can see, tknk's disc is unbalanced: ugml's stack is heavier than the other two. Even though the nodes above ugml are balanced, ugml itself is too heavy: it needs to be 8 units lighter for its stack to weigh 243 and keep the towers balanced. If this change were made, its weight would be 60.

Given that exactly one program is the wrong weight, what would its weight need to be to balance the entire tower?
*/

using Core

internal struct Pile
{
    val:      s32
    children: Array!{string}
}

internal struct ChildTotal
{
    rank:  u64
    total: s64
}

func day7B()
{
    let lines = expect File.readAllLines(puzzleInputPath("day07.txt"))
    var set:    HashTable!{string, Pile}
    var result: s64

    var r0 = expect Parser.RegExp.create(#raw "(\l+) \((\d+)\)")
    for l in lines
    {
        let subject = l.toString()
        discard r0.partialMatch(subject)
        let name   = r0.captureSpan(1).span
        let weight = r0.captureSpan(2).span
        set.add(subject[name.start until name.end], Pile{expect StrConv.toS32(subject[weight.start until weight.end])})
    }

    var r1 = expect Parser.RegExp.create(#raw "\l+")
    for l in lines
    {
        let n = r1.grepAll(deref l)
        if n.count == 1
        {
            continue
        }

        let self = set.find(n[0])
        for v in n[1 to]
        {
            self.value.children.add(v)
        }
    }

    func sum(set: *HashTable!{string, Pile}, result: *s64, w: Pile)->s64
    {
        if deref result
        {
            return 0
        }

        var total: s64
        var sums:  Array!{ChildTotal}

        for v, i in w.children
        {
            let s = sum(set, result, set.find(v).value)
            sums.add(ChildTotal{i, s})
            total += s
        }

        if sums.count > 1 and deref result == 0
        {
            sums.sort(func(x, y) => x.total <=> y.total)
            if sums[sums.count - 2].total != sums[sums.count - 1].total
            {
                let v = set.find(w.children[sums[sums.count - 1].rank])
                deref result = sums[sums.count - 2].total - sums[sums.count - 1].total + v.value.val
            }
        }

        return w.val + total
    }

    discard sum(ref set, ref result, set.find("eugwuhl").value)
    Swag.assert(result == 420)
}
