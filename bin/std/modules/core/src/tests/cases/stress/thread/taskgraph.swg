#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// Many frames of random graphs, each job spawning a load-dependent number of jobs: every job runs
// once, after each of its predecessors and after every job spawned by them.
#[Swag.TestTag("stress")]
#test
{
    const Roots = 2000_u32
    var rng: Random.Generator
    rng.seedU32(1234)

    var graph:    Threading.TaskGraph
    var clock:    AtomicValue!{u64}
    var started:  Array!{u64}
    var finished: Array!{u64}
    var spawned:  Array!{AtomicValue!{u32}}
    var broken:   AtomicFlag
    var edges:    Array!{{before: u32, after: u32}}
    started.resize(Roots)
    finished.resize(Roots)
    spawned.resize(Roots)

    for 20
    {
        graph.reset()
        clock.store(1)
        edges.clear()
        var nodes: Array!{Threading.TaskNode}
        for i in Roots
        {
            started[i]  = 0
            finished[i] = 0
            spawned[i].store(0)
            let index = i
            nodes.add(graph.add(func|ref clock, ref started, ref finished, ref spawned, index|(job)
            {
                started[index] = clock.add(1)
                for index % 5
                {
                    discard job.spawn(func|ref spawned, index|(_) { discard spawned[index].add(1) })
                }

                finished[index] = clock.add(1)
            }))

            for rng.nextU32() % 4 where i > 0
            {
                let before = rng.nextU32() % i
                graph.precede(nodes[before], nodes[i])
                edges.add({before, i})
            }
        }

        // A successor sees the jobs its predecessor spawned.
        for edge in edges
        {
            let before = edge.before
            let check  = graph.add(func|ref spawned, ref broken, before|(_)
            {
                if spawned[before].load() != before % 5
                {
                    discard broken.raise()
                }
            })
            graph.precede(nodes[before], check)
        }

        expect graph.run()
        for edge in edges
        {
            Swag.require(finished[edge.before] != 0 and finished[edge.before] < started[edge.after])
        }

        for i in Roots
        {
            Swag.require(started[i] != 0 and spawned[i].load() == i % 5)
        }

        Swag.require(not broken.isRaised())
    }
}
