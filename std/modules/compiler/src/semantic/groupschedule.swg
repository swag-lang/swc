#global internal
#global namespace Semantic

using Core

// Groups that a thread takes at once.
private const TakenTogether = 16

// Instructions of the groups taken at once, past which no other one is added.
private const TakenSize = 1_000_u64

// Judges the functions of a program from several threads: first their views, then the blocks that they release.
//
// A group of functions that call each other goes to one thread once the groups that it calls are judged. The threads share
// what is known of them, and nothing else than the groups that wait makes them wait for each other.
//
// The order in [[CallGroups]] decides what an analysis knows of another function, whatever the threads do. An address found
// in a constant can lead to a function that no call shows: when its summary is still to come, the analysis starts again
// after it.
struct GroupSchedule
{
    program:   *Program
    order:     *CallGroups
    isWrong:   *const Array!{bool}
    summaries: *BorrowSummaries
    releases:  *KnownReleases
    threads:   u32

    private
    {
        waits:     Array!{u32}     // Number of links to groups that each group waits for
        first:     Array!{u32}     // Last link to each group plus one, or zero
        links:     Array!{ReaderLink}
        size:      Array!{u64}     // Instructions of each group
        priority:  Array!{u64}     // Those of the longest chain of groups that starts there
        ready:     PriorityQueue!{ReadyGroup}
        left:      u32     // Groups that are not finished
        idle:      u32     // Threads without a group
        mutex:     Swag.Mutex
        condition: Swag.Condition
    }
}

private struct ReaderLink
{
    reader: u32     // Group that waits
    next:   u32     // Another link plus one, or zero
}

private struct ReadyGroup
{
    priority: u64
    group:    u32
}

// What a thread uses and gives.
private struct GroupWorker
{
    views:    ViewFollower
    releases: ReleaseFollower
    taken:    Array!{u32}
    done:     Array!{u32}
    missed:   Array!{MissedGroup}
}

// A group to start again after the one of a function.
private struct MissedGroup
{
    group, needed: u32
}

impl GroupSchedule
{
    // Judges the functions, and reports the mistakes in the order of the groups.
    mtd run()
    {
        .start()
        var workers: Array!{GroupWorker}
        for .threads
        {
            workers.add(GroupWorker{
                views: {program: .program, isWrong: .isWrong, summaries: .summaries},
                releases: {program: .program, known: .releases}})
        }

        Driver.forEachIndex(.threads, .threads, func|me, ref workers|(index: u64)
        {
            me.work(ref workers[index])
        })

        // The workers hold the summaries.
        if let proposal = .program.proposal
        {
            proposeClauses(.program, .summaries, proposal)
        }

        .reportViews(ref workers)
        .reportReleases(ref workers)
    }
}

private impl GroupSchedule
{
    mtd work(worker: *GroupWorker)
    {
        while .next(worker)
        {
            for group in worker.taken
            {
                .judge(group, worker)
            }
        }
    }

    mtd const judge(group: u32, worker: *GroupWorker)
    {
        let list   = .order.groupAt(group)
        let needed = worker.views.follow(list)
        if needed != NoValue
        {
            worker.missed.add(MissedGroup{group, needed})
            return
        }

        .summaries.endGroup(group)
        worker.releases.follow(group)
        worker.done.add(group)
    }

    // Finds what each group waits for.
    mtd start()
    {
        let known = .summaries
        let count = cast(u32, .order.starts.count - 1)
        known.startGroups(.order)
        .left = count
        .waits.resize(count)
        .first.resize(count)
        .size.resize(count)
        .priority.resize(count)
        .links.reserve(.order.links.count)
        for link in .order.links where known.groupOf[link.caller] != known.groupOf[link.callee]
        {
            .addLink(known.groupOf[link.caller], known.groupOf[link.callee])
        }

        .order.links.free()

        // The longest chain comes first: it is what the last thread would wait for.
        for group in reversed(count)
        {
            for function in .order.groupAt(group)
            {
                .size[group] += .program.module.functions[function].code.count
            }

            var after = 0_u64
            var at    = .first[group]
            while at != 0
            {
                let link = .links[at - 1]
                after = Math.max(after, .priority[link.reader])
                at    = link.next
            }

            .priority[group] = after + .size[group]
        }

        .ready.initialize(func(left, right) => left.priority > right.priority ? -1 : left.priority < right.priority ? 1 : 0)
        for group in count where .waits[group] == 0
        {
            .addReady(group)
        }
    }

    mtd addReady(group: u32) { .ready.push(ReadyGroup{.priority[group], group}) }

    mtd addLink(reader, group: u32)
    {
        .links.add(ReaderLink{reader, .first[group]})
        .first[group]  = cast(u32, .links.count)
        .waits[reader] += 1
    }

    // Takes back what a thread did, then waits for other groups. Returns false when none is left.
    mtd next(worker: *GroupWorker)->bool
    {
        .mutex.lock()
        defer .mutex.unlock()
        for group in worker.done
        {
            .finish(group)
        }

        for item in worker.missed
        {
            .postpone(item)
        }

        worker.done.clear()
        worker.missed.clear()
        worker.taken.clear()
        while .ready.isEmpty() and .left != 0
        {
            .idle += 1
            .condition.wait(ref .mutex)
            .idle -= 1
        }

        var size = 0_u64
        while not .ready.isEmpty() and worker.taken.count < TakenTogether and size < TakenSize
        {
            let group = .ready.pop().group
            size += .size[group]
            worker.taken.add(group)
        }

        if .idle != 0 and (.left == 0 or not .ready.isEmpty())
        {
            .condition.wakeAll()
        }

        return not worker.taken.isEmpty()
    }

    // Lets go the groups that only waited for this one.
    mtd finish(group: u32)
    {
        .left -= 1
        var at = .first[group]
        while at != 0
        {
            let link = .links[at - 1]
            .waits[link.reader] -= 1
            if .waits[link.reader] == 0
            {
                .addReady(link.reader)
            }

            at = link.next
        }
    }

    mtd postpone(item: MissedGroup)
    {
        let needed = .summaries.groupOf[item.needed]
        if .summaries.isEnded(needed)
        {
            .addReady(item.group)
        }
        else
        {
            .addLink(item.group, needed)
        }
    }

    mtd reportViews(workers: *Array!{GroupWorker})
    {
        var kept: Array!{ViewFindings}
        for ref worker in workers
        {
            for ref item in worker.views.findings
            {
                kept.add(#move item)
            }
        }

        let known    = .summaries
        let analyzer = ref workers[0].views.analyzer
        for index in .inOrder(ref kept)
        {
            let item     = ref kept[index]
            let function = item.function
            if not item.hasChanges
            {
                reportViewFindings(.program, function, ref item.items)
                continue
            }

            // The analysis starts from the same facts as the first time.
            let code    = ref .program.module.functions[function]
            let isAlone = .order.groupAt(known.groupOf[function]).count == 1 and not isRecursive(code, function)
            let record  = known.records[function]
            if isAlone and not record.isFixed
            {
                known.records[function] = {isKnown: true}
            }

            analyzer.analyze(ref .program.module, code, ref .program.marks[function], known, isAlone ? .Apart : known.levels[function], function)
            known.records[function] = record
            reportViewFindings(.program, function, ref analyzer.findings)
            reportChanges(.program, function, analyzer)
        }
    }

    mtd reportReleases(workers: *Array!{GroupWorker})
    {
        var kept: Array!{ReleaseFindings}
        for ref worker in workers
        {
            for ref item in worker.releases.findings
            {
                kept.add(#move item)
            }
        }

        for index in .inOrder(ref kept)
        {
            reportReleases(.program, ref kept[index])
        }
    }

    // Returns where the mistakes are, in the order of the groups. Those of one group are already in order.
    mtd const inOrder!{T}(kept: *const Array!{T})->Array!{u32}
    {
        var places: Array!{u64}
        for ref item, i in deref kept
        {
            places.add(cast(u64, .summaries.groupOf[item.function]) << 32 | i)
        }

        places.sort()
        var result: Array!{u32}
        for place in places
        {
            result.add(cast #wrap (u32, place))
        }

        return result
    }
}
