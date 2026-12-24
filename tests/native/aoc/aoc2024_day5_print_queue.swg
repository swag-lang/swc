#global private

// Advent of Code 2024 Day 5: validate page ordering rules and repair invalid
// updates through mutable/const references only, on fixed storage.

const MaxRules       = 21_u32
const MaxUpdates     = 6_u32
const MaxUpdatePages = 5_u32

struct RulePair
{
    before: s32
    after:  s32
}

struct Update
{
    count: u32
    pages: [MaxUpdatePages] s32
}

impl Update
{
    mtd opIndexPtr(index: u32)->*s32
    {
        Swag.assert(index < .count)
        return ref .pages[index]
    }

    mtd const opIndexPtr(index: u32)->*const s32
    {
        Swag.assert(index < .count)
        return ref .pages[index]
    }

    mtd const middle()->s32
    {
        Swag.assert(.count & 1_u32 == 1_u32)
        return .pages[.count / 2_u32]
    }
}

struct PrintQueueScenario
{
    ruleCount:   u32
    rules:       [MaxRules] RulePair
    updateCount: u32
    updates:     [MaxUpdates] Update
}

struct QueueAudit
{
    updateCount:        u32
    validUpdateCount:   u32
    orderedMiddleSum:   s32
    correctedMiddleSum: s32
}

const SampleScenario: PrintQueueScenario =
    PrintQueueScenario{
    ruleCount: 21_u32,
    rules:
    [
        RulePair{before: 47, after: 53},
        RulePair{before: 97, after: 13},
        RulePair{before: 97, after: 61},
        RulePair{before: 97, after: 47},
        RulePair{before: 75, after: 29},
        RulePair{before: 61, after: 13},
        RulePair{before: 75, after: 53},
        RulePair{before: 29, after: 13},
        RulePair{before: 97, after: 29},
        RulePair{before: 53, after: 29},
        RulePair{before: 61, after: 53},
        RulePair{before: 97, after: 53},
        RulePair{before: 61, after: 29},
        RulePair{before: 47, after: 13},
        RulePair{before: 75, after: 47},
        RulePair{before: 97, after: 75},
        RulePair{before: 47, after: 61},
        RulePair{before: 75, after: 61},
        RulePair{before: 47, after: 29},
        RulePair{before: 75, after: 13},
        RulePair{before: 53, after: 13}
    ],
    updateCount: 6_u32,
    updates:
    [
        Update{count: 5_u32, pages: [75, 47, 61, 53, 29]},
        Update{count: 5_u32, pages: [97, 61, 53, 29, 13]},
        Update{count: 3_u32, pages: [75, 29, 13, 0, 0]},
        Update{count: 5_u32, pages: [75, 97, 47, 61, 53]},
        Update{count: 3_u32, pages: [61, 13, 29, 0, 0]},
        Update{count: 5_u32, pages: [97, 13, 75, 29, 47]}
    ]
    }

const TieBreakScenario: PrintQueueScenario =
    PrintQueueScenario{
    ruleCount: 2_u32,
    rules:
    [
        RulePair{before: 10, after: 30},
        RulePair{before: 20, after: 30}
    ],
    updateCount: 3_u32,
    updates:
    [
        Update{count: 3_u32, pages: [10, 20, 30, 0, 0]},
        Update{count: 3_u32, pages: [30, 20, 10, 0, 0]},
        Update{count: 3_u32, pages: [30, 10, 20, 0, 0]}
    ]
    }

func clearUpdate(result: *Update)
{
    result.count = 0_u32
    for index in MaxUpdatePages
    {
        result.pages[cast(u32, index)] = 0
    }
}

func writePage(result: *s32, value: s32)
{
    deref result = value
}

func copyUpdate(result: *Update, source: Update)
{
    clearUpdate(result)
    result.count = source.count

    for idx in source.count
    {
        let index = cast(u32, idx)
        writePage(ref result.pages[index], source[index])
    }
}

func findPageIndex(result: *u32, update: Update, page: s32)->bool
{
    deref result = 0_u32

    for idx in update.count
    {
        let index = cast(u32, idx)
        if update[index] == page
        {
            deref result = index
            return true
        }
    }

    return false
}

func hasRule(scenario: PrintQueueScenario, before, after: s32)->bool
{
    for index in scenario.ruleCount
    {
        let rule = ref scenario.rules[cast(u32, index)]
        if rule.before == before and rule.after == after
        {
            return true
        }
    }

    return false
}

func isOrderedUpdate(scenario: PrintQueueScenario, update: Update)->bool
{
    for index in scenario.ruleCount
    {
        let rule = ref scenario.rules[cast(u32, index)]

        var beforeIndex: u32
        var afterIndex:  u32
        let hasBefore = findPageIndex(ref beforeIndex, update, rule.before)
        let hasAfter  = findPageIndex(ref afterIndex, update, rule.after)

        if hasBefore and hasAfter and beforeIndex > afterIndex
        {
            return false
        }
    }

    return true
}

func hasIncomingRule(scenario: PrintQueueScenario, source: Update, used: [MaxUpdatePages] bool, candidateIndex: u32)->bool
{
    let candidatePage = source[candidateIndex]

    for index in source.count
    {
        let otherIndex = cast(u32, index)
        if used[otherIndex] or otherIndex == candidateIndex
        {
            continue
        }

        let otherPage = source[otherIndex]
        if hasRule(scenario, otherPage, candidatePage)
        {
            return true
        }
    }

    return false
}

func repairUpdate(result: *Update, scenario: PrintQueueScenario, source: Update)
{
    clearUpdate(result)
    result.count = source.count

    var used:       [MaxUpdatePages] bool
    var writeIndex: u32

    while writeIndex < source.count
    {
        var found = false

        for candidateIndex in source.count
        {
            if used[candidateIndex]
            {
                continue
            }
            if hasIncomingRule(scenario, source, used, candidateIndex)
            {
                continue
            }

            writePage(ref result.pages[writeIndex], source[candidateIndex])
            used[candidateIndex] = true
            writeIndex += 1_u32
            found      = true
            break
        }

        Swag.assert(found)
    }
}

func sameUpdate(lhs, rhs: Update)->bool
{
    if lhs.count != rhs.count
    {
        return false
    }

    for idx in lhs.count
    {
        let index = cast(u32, idx)
        if lhs[index] != rhs[index]
        {
            return false
        }
    }

    return true
}

func auditQueue(result: *QueueAudit, scenario: PrintQueueScenario)
{
    result.updateCount = scenario.updateCount

    for index in scenario.updateCount
    {
        let update = ref scenario.updates[cast(u32, index)]

        if isOrderedUpdate(scenario, update)
        {
            result.orderedMiddleSum += update.middle()
            result.validUpdateCount += 1_u32
        }
        else
        {
            var repaired: Update
            repairUpdate(ref repaired, scenario, update)
            result.correctedMiddleSum += repaired.middle()
        }
    }
}

#test
{
    var update: Update = Update{count: 3_u32, pages: [75, 47, 61, 0, 0]}
    let first = update[0]
    writePage(ref update.pages[1], 53)

    var copied: Update
    copyUpdate(ref copied, ref update)

    Swag.require(first == 75)
    Swag.require(update[1] == 53)
    Swag.require(update.middle() == 53)
    Swag.require(sameUpdate(ref copied, ref update))

    let frozen = update
    Swag.require(frozen[2] == 61)
}

#test
{
    var sample = SampleScenario
    var sampleAudit: QueueAudit
    auditQueue(ref sampleAudit, ref sample)

    var repaired0: Update
    repairUpdate(ref repaired0, ref sample, ref sample.updates[3])
    let expected0: Update = Update{count: 5_u32, pages: [97, 75, 47, 61, 53]}

    var repaired1: Update
    repairUpdate(ref repaired1, ref sample, ref sample.updates[4])
    let expected1: Update = Update{count: 3_u32, pages: [61, 29, 13, 0, 0]}

    var repaired2: Update
    repairUpdate(ref repaired2, ref sample, ref sample.updates[5])
    let expected2: Update = Update{count: 5_u32, pages: [97, 75, 47, 29, 13]}

    Swag.require(isOrderedUpdate(ref sample, ref sample.updates[0]))
    Swag.require(not isOrderedUpdate(ref sample, ref sample.updates[3]))
    Swag.require(sampleAudit.updateCount == 6_u32)
    Swag.require(sampleAudit.validUpdateCount == 3_u32)
    Swag.require(sampleAudit.orderedMiddleSum == 143)
    Swag.require(sampleAudit.correctedMiddleSum == 123)
    Swag.require(sameUpdate(ref repaired0, ref expected0))
    Swag.require(sameUpdate(ref repaired1, ref expected1))
    Swag.require(sameUpdate(ref repaired2, ref expected2))
}

#test
{
    var tieBreak = TieBreakScenario
    var tieBreakAudit: QueueAudit
    auditQueue(ref tieBreakAudit, ref tieBreak)

    var repairedA: Update
    repairUpdate(ref repairedA, ref tieBreak, ref tieBreak.updates[1])
    let expectedA: Update = Update{count: 3_u32, pages: [20, 10, 30, 0, 0]}

    var repairedB: Update
    repairUpdate(ref repairedB, ref tieBreak, ref tieBreak.updates[2])
    let expectedB: Update = Update{count: 3_u32, pages: [10, 20, 30, 0, 0]}

    Swag.require(tieBreakAudit.updateCount == 3_u32)
    Swag.require(tieBreakAudit.validUpdateCount == 1_u32)
    Swag.require(tieBreakAudit.orderedMiddleSum == 20)
    Swag.require(tieBreakAudit.correctedMiddleSum == 30)
    Swag.require(sameUpdate(ref repairedA, ref expectedA))
    Swag.require(sameUpdate(ref repairedB, ref expectedB))
}
