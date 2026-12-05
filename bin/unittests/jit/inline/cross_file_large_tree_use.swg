#global namespace InlineLargeTreeCrossFile

// The expansions of the declarations in 'cross_file_large_tree_decl.swg'. Each test is analyzed
// on its own, so the expansions meet the declaring file's tree from several threads.

#test
{
    Swag.require(weigh(5, 2) == 22)
    Swag.require(weigh(-1, 3) == -18)
    Swag.require(clampTo(7, 0, 5) == 5)
    Swag.require(clampTo(-2, 0, 5) == 0)
    Swag.require(clampTo(-2.5, -1.0, 1.0) == -1.0)
    Swag.require(clampTo(0.5, -1.0, 1.0) == 0.5)
}

// 'add' and 'average' read the receiver's fields by their bare names.
#test
{
    var tally: Tally
    for i in 10
    {
        tally.add(weigh(cast(s32, i), 0))
    }
    Swag.require(tally.sum == 270 and tally.average() == 27)
}

#test
{
    var tallies: [2] Tally
    tallies[1].add(4)
    tallies[1].add(clampTo(9, 0, 8))
    Swag.require(tallies[0].average() == 0 and tallies[1].average() == 6)
}

#test
{
    var tally: Tally
    repeatWeighed(3)
    {
        tally.add(weight)
    }
    Swag.require(tally.sum == 6 and tally.count == 3)
}

// The caller's blocks run inside the macro body with bindings made by another expansion.
#test
{
    var total = 0
    repeatWeighed(5)
    {
        total += index * weight
    }
    Swag.require(total == 140)

    var clamped = 0
    repeatWeighed(4) #code(i, w)
    {
        clamped += clampTo(w, 0, 6)
    }
    Swag.require(clamped == 14)
}
