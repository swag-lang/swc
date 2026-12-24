#global internal
#global namespace Semantic

using Core

// Functions that a thread takes at once.
private const TakenTogether = 16_u64

// Instructions below which a turn is not worth another thread.
private const MinTurnSize = 4_000_u64

// Analyzes the views of a program from several threads.
//
// A turn takes every group of functions whose callees are analyzed. A function alone in its group only reads what the
// earlier turns wrote, so that the threads share these. The few that call each other follow, one group after the other.
//
// The order in [[CallGroups]] decides what an analysis knows of another function, as on one thread. An address found in
// a constant can lead to a function that no call shows: when its summary is still to come, the analysis starts again
// after it.
struct ViewSchedule
{
    program:   *Program
    order:     *CallGroups
    isWrong:   *const Array!{bool}
    summaries: *BorrowSummaries
    threads:   u32

    private
    {
        waits:    Array!{u32}     // Number of links to groups that each group waits for
        first:    Array!{u32}     // Last link to each group plus one, or zero
        links:    Array!{ReaderLink}
        ready:    Array!{u32}     // Groups of this turn
        next:     Array!{u32}     // Those of the next one
        findings: Array!{ViewFindings}
    }
}

private struct ReaderLink
{
    reader: u32     // Group that waits
    next:   u32     // Another link plus one, or zero
}

// What a thread uses and gives.
private struct ViewWorker
{
    analyzer: BorrowAnalyzer
    part:     BorrowSummaries     // Its record number `i` is for the function number `i` of `done`
    done:     Array!{u32}
    missed:   Array!{ReaderLink}     // Functions to start again, each one with the function that it needs
    findings: Array!{ViewFindings}
}

impl ViewSchedule
{
    // Writes the summaries, and reports the mistakes in the order of the groups.
    mtd run()
    {
        .start()
        var workers: Array!{ViewWorker}
        workers.resize(.threads)
        var alone:  Array!{u32}
        var others: Array!{u32}
        while not .ready.isEmpty()
        {
            alone.clear()
            others.clear()
            var size = 0_u64
            for group in .ready
            {
                let list = .order.groupAt(group)
                let code = ref .program.module.functions[list[0]]
                if list.count != 1 or isRecursive(code, list[0])
                {
                    others.add(group)
                }
                else if code.code.isEmpty() or (deref .isWrong)[list[0]]
                {
                    .finish(group)
                }
                else
                {
                    size += code.code.count
                    alone.add(list[0])
                    .summaries.records[list[0]].isKnown = true
                }
            }

            .analyzeAlone(alone.toSlice(), size, ref workers)
            for group in others
            {
                .analyzeTogether(group, ref workers[0].analyzer)
            }

            .ready.clear()
            .ready.add(.next.toSlice())
            .next.clear()
        }

        .report(ref workers[0].analyzer)
        .summaries.groupOf.clear()
        .summaries.isDone.clear()
    }

    // Reports what was kept, in the order of the groups. The functions of one group are already in order.
    private mtd report(analyzer: *BorrowAnalyzer)
    {
        let known = .summaries
        var places: Array!{u64}
        for ref item, i in .findings
        {
            places.add(cast(u64, known.groupOf[item.function]) << 32 | i)
        }

        places.sort()
        for place in places
        {
            let item     = ref .findings[cast #wrap (u32, place)]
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
            giveFindings(.program, function, analyzer, null)
        }
    }

    // Finds what each group waits for.
    private mtd start()
    {
        let groups = .order.starts.count - 1
        let known  = .summaries
        known.groupOf.resize(.program.module.functions.count)
        known.isDone.resize(groups)
        .waits.resize(groups)
        .first.resize(groups)
        for i in cast(u32, groups)
        {
            for function in .order.groupAt(i)
            {
                known.groupOf[function] = i
            }
        }

        .links.reserve(.order.links.count)
        for link in .order.links where known.groupOf[link.caller] != known.groupOf[link.callee]
        {
            .addLink(known.groupOf[link.caller], known.groupOf[link.callee])
        }

        .order.links.free()
        for i in cast(u32, groups) where .waits[i] == 0
        {
            .ready.add(i)
        }
    }

    private mtd addLink(reader, group: u32)
    {
        .links.add(ReaderLink{reader, .first[group]})
        .first[group]  = cast(u32, .links.count)
        .waits[reader] += 1
    }

    // Lets go the groups that only waited for this one.
    private mtd finish(group: u32)
    {
        .summaries.isDone[group] = true
        var at = .first[group]
        while at != 0
        {
            let link = .links[at - 1]
            .waits[link.reader] -= 1
            if .waits[link.reader] == 0
            {
                .next.add(link.reader)
            }

            at = link.next
        }
    }

    // Makes a group start again after the one of `function`.
    private mtd postpone(group, function: u32)
    {
        let needed = .summaries.groupOf[function]
        if .summaries.isDone[needed]
        {
            .next.add(group)
            return
        }

        .addLink(group, needed)
    }

    private mtd analyzeAlone(list: [..] const u32, size: u64, workers: *Array!{ViewWorker})
    {
        let threads = size < MinTurnSize ? 1_u32 : .threads
        var next: Swag.AtomicValue!{u64}
        Driver.forEachIndex(threads, threads, func|me, list, workers, ref next|(index: u64)
        {
            let worker = ref (deref workers)[index]
            for
            {
                let first = next.add(TakenTogether)
                if first >= list.count
                {
                    break
                }

                for i in first until Math.min(first + TakenTogether, list.count)
                {
                    me.analyzeOne(list[i], worker)
                }
            }
        })

        for ref worker in deref workers
        {
            .summaries.take(ref worker.part, worker.done.toSlice())
        }

        for ref worker in deref workers
        {
            for function in worker.done
            {
                .finish(.summaries.groupOf[function])
            }

            for link in worker.missed
            {
                .postpone(.summaries.groupOf[link.reader], link.next)
            }

            for ref item in worker.findings
            {
                .findings.add(#move item)
            }

            worker.done.clear()
            worker.missed.clear()
            worker.findings.clear()
        }
    }

    private mtd const analyzeOne(function: u32, worker: *ViewWorker)
    {
        let known    = .summaries
        let analyzer = ref worker.analyzer
        analyzer.analyze(ref .program.module, ref .program.module.functions[function], ref .program.marks[function], known, known.levels[function], function)
        if analyzer.missed != NoValue
        {
            worker.missed.add(ReaderLink{function, analyzer.missed})
            return
        }

        let index = cast(u32, worker.done.count)
        worker.done.add(function)
        worker.part.records.add(known.records[function])
        worker.part.levels.add(known.levels[function])
        worker.part.settled = known.settled
        discard worker.part.keep(function, analyzer, index)
        giveFindings(.program, function, analyzer, ref worker.findings)
    }

    private mtd analyzeTogether(group: u32, analyzer: *BorrowAnalyzer)
    {
        let known = .summaries
        let list  = .order.groupAt(group)
        var records: Array!{CallSummary}
        var levels:  Array!{MergeLevel}
        for function in list
        {
            records.add(known.records[function])
            levels.add(known.levels[function])
        }

        let count  = .findings.count
        let missed = analyzeGroup(.program, list, .isWrong, known, analyzer, ref .findings)
        if missed == NoValue
        {
            .finish(group)
            return
        }

        .findings.resize(count)
        for function, i in list
        {
            known.records[function] = records[i]
            known.levels[function]  = levels[i]
        }

        .postpone(group, missed)
    }
}
