#global internal
#global namespace Semantic

using Core, Swag

// Groups that a thread takes at once.
private const TakenTogether = 16

// Instructions of the groups taken at once, past which no other one is added.
private const TakenSize = 1_000_u64

// Judges the functions of a program from several threads: first their views, then the blocks that they release.
//
// A group of functions that call each other goes to one thread once the groups that it calls are judged. The threads share
// what is known of them, and nothing else than the groups that wait makes them wait for each other.
//
// The checkers of strict safety judge the functions of a strict source, so that only those that other code can reach are
// analyzed here: what they do tells what this code does.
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
        isNeeded:  Array!{bool}     // By group, empty when all are analyzed
        calleesAt: Array!{u32}      // By group: its first one in `callees`
        callees:   Array!{u32}      // Groups that the functions of each group call
        left:      u32              // Groups that are not finished
        idle:      u32              // Threads without a group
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
    notes:    JudgmentNotes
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
        var workers = .makeWorkers()
        .start(ref workers[0])
        .judgeAll(ref workers)

        // The workers hold the summaries.
        if let proposal = .program.proposal
        {
            proposeClauses(.program, .summaries, proposal)
        }

        .reportViews(ref workers)
        .reportReleases(ref workers)
    }

    // Judges all the functions without reporting anything, and keeps the results in memory of `allocator`.
    mtd keep(result: *KeptJudgments, allocator: maybe Swag.IAllocator)
    {
        let isWrong = ref .releases.isWrong
        var read: Array!{NotedPlace}
        var workers = .makeWorkers()
        for ref worker in workers
        {
            worker.views.notes    = ref worker.notes
            worker.releases.notes = ref worker.notes
        }

        .start(null)
        .judgeAll(ref workers)
        for ref worker in workers
        {
            read.add(worker.notes.read.toSlice())
            for function in worker.notes.others
            {
                isWrong[function] = true
            }

            for ref item in worker.views.findings
            {
                isWrong[item.function] = true
            }

            for ref item in worker.releases.findings
            {
                isWrong[item.function] = true
            }
        }

        // The workers hold the summaries.
        let context  = Swag.getContext()
        let previous = context.allocator
        context.allocator = allocator
        defer context.allocator = previous
        result.keep(.program, .order, .summaries, .releases, ref read)
    }
}

private impl GroupSchedule
{
    mtd const makeWorkers()->Array!{GroupWorker}
    {
        var workers: #returntype
        for .threads
        {
            workers.add(GroupWorker{
                views: {program: .program, isWrong: .isWrong, summaries: .summaries},
                releases: {program: .program, known: .releases}})
        }

        return workers
    }

    mtd judgeAll(workers: *Array!{GroupWorker})
    {
        Driver.forEachIndex(.threads, .threads, func|me, workers|(index: u64)
        {
            me.work(ref workers[index])
        })
    }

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

    // Chooses the groups to judge, and finds what each one waits for.
    //
    // `worker` judges some of them now. Without it, all the groups are chosen and wait.
    mtd start(worker: maybe *GroupWorker)
    {
        let known = .summaries
        let count = cast(u32, .order.starts.count - 1)
        let isAll = worker == null or not .program.isStrict or .program.proposal != null
        known.startGroups(.order)
        .left = count
        if worker != null and (not isAll or not .program.keptJudgments.isEmpty())
        {
            .listCallees(count)
            .takeKept(count, worker)
            .chooseNeeded(count, isAll)
        }

        .waits.resize(count)
        .first.resize(count)
        .size.resize(count)
        .priority.resize(count)
        .links.reserve(.order.links.count)
        for link in .order.links where known.groupOf[link.caller] != known.groupOf[link.callee] and
                                       .needs(known.groupOf[link.caller]) and
                                       not known.isEnded(known.groupOf[link.callee])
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
        for group in count where .waits[group] == 0 and .needs(group)
        {
            .addReady(group)
        }
    }

    mtd const needs(group: u32)->bool => .isNeeded.isEmpty() or .isNeeded[group]

    // Lists the groups that each group calls.
    mtd listCallees(count: u32)
    {
        let groupOf = ref .summaries.groupOf
        .calleesAt.resize(count + 1)
        for link in .order.links where groupOf[link.caller] != groupOf[link.callee]
        {
            .calleesAt[groupOf[link.caller]] += 1
        }

        for i in count
        {
            .calleesAt[i + 1] += .calleesAt[i]
        }

        .callees.resize(.calleesAt[count])
        for link in .order.links where groupOf[link.caller] != groupOf[link.callee]
        {
            let group = groupOf[link.caller]
            .calleesAt[group] -= 1
            .callees[.calleesAt[group]] = groupOf[link.callee]
        }
    }

    // Takes the results that the program kept for the functions of the imported modules.
    //
    // The one of a group is still good when nothing it comes from changed, and when those that it calls are good.
    //
    // Some functions that the compiler writes list the types of the whole program, and nearly all of the program leads to
    // them: they are judged here, since they still do the same thing for their callers.
    mtd takeKept(count: u32, worker: *GroupWorker)
    {
        let kept = ref .program.keptJudgments
        if kept.isEmpty()
        {
            return
        }

        // A group comes after those that it calls.
        var answers: Answers
        for group in count
        {
            let list = .order.groupAt(group)
            if not .canTake(group)
            {
                continue
            }

            if kept.fits(.program, .summaries, ref .releases.isWrong, list, ref answers)
            {
                kept.give(.summaries, .releases, group, list)
            }
            else if .listsTypes(list) and .takesAgain(group, worker)
            {
                .summaries.endGroup(group)
            }
        }
    }

    // Returns whether the results of the groups that a group calls are all taken.
    mtd const canTake(group: u32)->bool
    {
        for i in .calleesAt[group] until .calleesAt[group + 1] where not .summaries.isEnded(.callees[i])
        {
            return false
        }

        return true
    }

    // Returns whether the functions of a group were kept, but tell the types of the program.
    mtd const listsTypes(list: [..] const u32)->bool
    {
        let texts = .program.texts != 0 ? .program.function(.program.texts - 1).target : NoValue
        for function in list where function >= .program.keptJudgments.count() or not .summaries.viewers[function] and function != texts
        {
            return false
        }

        return true
    }

    // Judges a group now. Returns whether the result is the one that was kept.
    mtd takesAgain(group: u32, worker: *GroupWorker)->bool
    {
        let kept = ref .program.keptJudgments
        let list = .order.groupAt(group)
        if worker.views.follow(list) == NoValue
        {
            worker.releases.follow(group)
            if kept.isFollowed(list[0]) and hasSmallCode(.program, list)
            {
                worker.releases.followSmall(group)
            }

            if kept.isSame(.program, .summaries, .releases, list)
            {
                return true
            }
        }

        for function in list
        {
            .summaries.forget(function)
        }

        return false
    }

    // Finds the groups to judge that no kept result ends: those with a function that is not strict, or all of them, and those that
    // they lead to.
    mtd chooseNeeded(count: u32, isAll: bool)
    {
        // A group comes after those that it calls.
        .isNeeded.resize(count)
        .left = 0
        for group in reversed(count) where not .summaries.isEnded(group)
        {
            .isNeeded[group] = .isNeeded[group] or isAll
            for function in .order.groupAt(group) where not isStrictCode(.program, function)
            {
                .isNeeded[group] = true
            }

            for i in .calleesAt[group] until .calleesAt[group + 1] where .isNeeded[group] and not .summaries.isEnded(.callees[i])
            {
                .isNeeded[.callees[i]] = true
            }

            .left += .isNeeded[group] ? 1_u32 : 0
        }
    }

    // Adds a group that no call led to, and those that it calls.
    mtd require(group: u32)
    {
        if .needs(group)
        {
            return
        }

        var added: Array!{u32}
        added.add(group)
        .isNeeded[group] = true
        while not added.isEmpty()
        {
            let next = added.popBack()
            .left += 1
            for i in .calleesAt[next] until .calleesAt[next + 1] where not .summaries.isEnded(.callees[i])
            {
                if not .isNeeded[.callees[i]]
                {
                    .isNeeded[.callees[i]] = true
                    added.add(.callees[i])
                }

                .addLink(next, .callees[i])
            }

            if .waits[next] == 0
            {
                .addReady(next)
            }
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
            .require(needed)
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
        let follower = ref workers[0].views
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

            follower.analyze(function, isAlone ? .Apart : known.levels[function])
            known.records[function] = record
            reportViewFindings(.program, function, ref follower.analyzer.findings)
            reportChanges(.program, function, ref follower.analyzer)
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
