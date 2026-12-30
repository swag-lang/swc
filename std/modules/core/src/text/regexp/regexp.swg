#global #[Swag.StrictSafety]
#global namespace Parser

using Errors

// One occurrence of a pattern in a subject, as byte offsets into that subject.
public struct Span
{
    public readonly
    {
        start: u64     // Offset of the first byte of the occurrence.
        end:   u64     // Offset just past its last byte.
    }
}

// Caps pattern size and expansion when compiling a regular expression.
public struct RegExpCompileLimits
{
    public
    {
        patternBytes:   u64     // Maximum number of UTF-8 bytes accepted as a pattern.
        expansionSteps: u64     // Maximum combined expansion visits and emitted instructions.
    }
}

// Limits one or more successive regular expression searches.
public struct RegExpSearchBudget
{
    public
    {
        stepsRemaining: u64     // Work left. Each search deducts the steps it used.
        stackEntries:   u64     // Maximum live entries in each of the choice and capture stacks.
    }
}

// Reports what a bounded search established.
public enum RegExpFindStatus
{
    NoMatch       // The searched portion of the subject has no occurrence.
    Match         // The result contains an occurrence.
    Exhausted     // A work or stack limit stopped the search before it had an answer.
    Cancelled     // The current task was asked to stop.
}

// A compiled regular expression.
//
// A pattern is compiled once and then matched against as many subjects as needed. Compiling
// is the only step that can fail; every match operation answers rather than fails.
//
// ```swag
// var expr = try Parser.RegExp.create(#raw "(\d+)-(\w+)")
// if expr.match("42-answer")
// {
//     Swag.assert(expr.getCapture(1) == "42")
//     Swag.assert(expr.getCapture(2) == "answer")
// }
// ```
//
// A search takes time proportional to the length of the subject, whatever the pattern: the
// engines behind it explore every branch of the pattern at once rather than one after another,
// so no pattern and no subject can make one search cost exponentially more than another. The
// one exception is a backreference, which no automaton can decide: a pattern that uses one is
// searched by trying the branches in turn, with a bound on how far that goes.
//
// Every operation reports what it found in the *last* subject it was given: [[Core.Parser.RegExp.getCapture]]
// and [[Core.Parser.RegExp.captures]] return slices of that subject, and they stay valid only
// as long as it does. A failed match clears them.
//
// The supported syntax is:
//
// | `.`               | any scalar value, line feed included
// | `*` `+` `?`       | zero or more, one or more, zero or one
// | `{n}` `{n,}` `{n,m}` | exactly, at least, or between that many repetitions
// | `*?` `+?` `??` `{n,m}?` | the same, preferring the shortest match
// | `a\|b`             | either side
// | `(...)`           | capturing group
// | `(?:...)`         | group that does not capture
// | `(?<name>...)`    | capturing group with a name, also spelled `(?'name'...)` and `(?P<name>...)`
// | `(?i)` `(?m)` `(?s)` | case-insensitive, multi-line, dot-matches-line-feed, for the rest of the group
// | `(?i:...)`        | the same, for one group only
// | `[abc]` `[a-z]`   | any of those scalar values
// | `[^abc]`          | any scalar value but those
// | `[[:alpha:]]`     | a POSIX class: `alnum`, `alpha`, `ascii`, `blank`, `cntrl`, `digit`, `graph`, `lower`, `print`, `punct`, `space`, `upper`, `word`, `xdigit`
// | `\d` `\w` `\s` `\l` `\u` | digit, word, space, lower-case and upper-case classes; the upper-case spelling of each is its complement
// | `\pL` `\p{Lu}`    | a Unicode property: `L`, `Ll`, `Lu`, `Lt`, `N`, `Nd`, `S`, `Sm`, `Z`, `White_Space`; `\P` is its complement
// | `^` `$`           | start and end of the subject, or of a line under `(?m)`
// | `\A` `\z`         | start and end of the subject, whatever the flags
// | `\b` `\B`         | at a word boundary, and anywhere but at one
// | `\n` `\t` `\x41` `\x{1F600}` | one scalar value by escape, by hexadecimal byte, or by hexadecimal code point
// | `\1` to `\9`      | what that capture group matched
#[Swag.Opaque]
public struct RegExp
{
    private
    {
        program:            Regex.Program         // The compiled pattern.
        reverse:            Regex.Program         // The same pattern, to find where a match starts.
        prefilter:          Regex.Prefilter       // The vectorized scan that finds candidate offsets.
        anchorOnCandidates: bool                  // Whether the scan is selective enough to try the pattern at each hit.
        innerScan:          Regex.Prefilter       // The scan for a literal every match must contain.
        innerPrefix:        Regex.Program         // Reverse program of the pattern before that literal.
        innerDfa:           Regex.Dfa             // The automaton that runs it.
        innerAlphabet:      Regex.ByteSet         // Every byte that part of the pattern can consume.
        useInner:           bool                  // Whether looking for the inner literal beats looking for a start byte.
        forwardDfa:         Regex.Dfa             // The automaton that finds where a match ends.
        reverseDfa:         Regex.Dfa             // The automaton that finds where it starts.
        vm:                 Regex.PikeVm          // The engine that reports capture groups.
        backtracker:        Regex.Backtracker     // The engine that runs backreferences.
        slots:              Array!{u64}           // Capture slots of the last match, when the pattern has groups.
        matchStart:         u64                   // Span of the last match. A pattern without capture
        matchEnd:           u64                   // groups needs nothing else, and pays for nothing else.
        captureNames:       Array!{String}        // Name of each capture group, empty when it has none.
        subject:            string = ""           // Subject of the last match; the captures point into it.
        matched:            bool                  // Whether the last match succeeded.
        automataAnswered:   bool                  // Whether the automata settled the last search on their own.
        compiled:           bool                  // Whether a pattern was compiled.
    }
}

public impl RegExp
{
    // Compiles a pattern and returns the expression.
    //
    // With `ignoreCase`, every literal and every class in the pattern matches both cases;
    // `(?i)` and `(?-i)` change that for part of a pattern.
    func create(expr: string, ignoreCase = false)->RegExp fail
        where result from nothing
    {
        var result: #returntype
        try result.compile(expr, ignoreCase)
        return result
    }

    // Compiles a pattern into this expression, replacing whatever it held.
    mtd compile(expr: string, ignoreCase = false) fail
        where ends me
    {
        try .compile(expr, {patternBytes: Swag.U64.Max, expansionSteps: Swag.U64.Max}, ignoreCase)
    }

    // Compiles a pattern subject to the supplied source and expansion limits.
    //
    // Raises [[Core.Errors.OverflowError]] when it would exceed a limit and leaves the expression
    // uncompiled. A syntax error also leaves it uncompiled.
    mtd compile(expr: string, limits: RegExpCompileLimits, ignoreCase = false) fail
        where ends me
    {
        .clear()
        defer #fail .clear()
        if expr.count > limits.patternBytes
        {
            fail OverflowError{"regular expression exceeds the pattern size limit"}
        }

        var flags: Regex.Flags
        flags.ignoreCase = ignoreCase

        var ast = try Regex.Ast.parse(expr, flags)
        .program      = try Regex.Program.compile(ref ast, false, expansionSteps: limits.expansionSteps)
        .reverse      = try Regex.Program.compile(ref ast, true, expansionSteps: .program.expansionSteps)
        .prefilter    = Regex.Prefilter.fromProgram(ref .program)
        .captureNames = ast.captureNames

        .slots.resize(.program.slotCount)
        try .prepareInnerLiteral(ref ast, .reverse.expansionSteps)
        .compiled = true

        // A hit that costs one anchored attempt is only worth it while hits are rare; past
        // that, reading forwards once and backwards once over the whole subject is cheaper.
        const SelectiveScanRate = 50_u32
        .anchorOnCandidates = .prefilter.isEnabled() and
                              not .program.anchoredStart and
                              .prefilter.candidatesPerThousand() <= SelectiveScanRate
    }

    // Releases everything the expression holds and leaves it uncompiled.
    mtd clear()
        where ends me
    {
        .program    = {}
        .reverse    = {}
        .innerDfa   = {}
        .forwardDfa = {}
        .reverseDfa = {}
        .captureNames.clear()
        .slots.clear()
        .subject  = ""
        .matched  = false
        .compiled = false
    }

    // Releases everything the expression holds.
    mtd opDrop()
        where ends me
    {
        .clear()
    }

    // Returns the number of capturing groups in the pattern, not counting the whole match.
    mtd const captureCount()->u32 => .program.captureCount

    //
    // Matching.
    //

    // Returns whether the whole subject matches the pattern.
    //
    // The subject must match from its first byte to its last one: `abc` matches the pattern
    // `abc` but `abcd` does not. Use [[Core.Parser.RegExp.grep]] to look for an occurrence
    // inside a subject.
    mtd match(str: maybe string)->bool
        where .subject keeps str
        where ends .forwardDfa
        where ends .backtracker
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm => .search(str orelse "", 0, true, true)

    // Compiles the pattern, then returns whether the whole subject matches it.
    mtd match(expr: string, str: string, ignoreCase = false)->bool fail
        where .subject keeps str
        where ends me
    {
        try .compile(expr, ignoreCase)
        return .match(str)
    }

    // Returns the occurrence of the pattern at the start of the subject, or `null` when there is none.
    //
    // The returned string points into `str`.
    mtd partialMatch(str: maybe string)->maybe string
        where result from str
        where .subject keeps str
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        if str == null
        {
            .clearMatchResult("")
            return null
        }

        let subject = str orelse ""
        if not .search(subject, 0, true, false)
        {
            return null
        }

        return subject[.matchStart until .matchEnd]
    }

    // Returns the first occurrence of the pattern in the subject, or `null` when there is none.
    //
    // The returned string points into `str`.
    mtd grep(str: maybe string)->maybe string
        where result from str
        where .subject keeps str
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        if str == null
        {
            .clearMatchResult("")
            return null
        }

        let subject = str orelse ""
        if not .search(subject, 0, false, false)
        {
            return null
        }

        return subject[.matchStart until .matchEnd]
    }

    // Compiles the pattern, then returns its first occurrence in the subject.
    func grep(expr: string, str: maybe string)->maybe string fail
        where result from str
    {
        var expression = try create(expr)
        return expression.grep(str)
    }

    // Returns every occurrence of the pattern in the subject, in order.
    //
    // Occurrences never overlap: each search starts where the previous occurrence ended. An
    // empty occurrence is reported, and the next search then starts one scalar value further,
    // so a pattern that matches the empty string yields one occurrence per position rather
    // than looping. The returned strings point into `str`.
    mtd grepAll(str: maybe string)->Array!{string}
        where result from str
        where .subject keeps str
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        var result: #returntype

        let subject = str orelse ""
        for ref span in .findAll(str)
        {
            result.add(subject[span.start until span.end])
        }

        return result
    }

    // Compiles the pattern, then returns every occurrence of it in the subject.
    func grepAll(expr: string, str: maybe string)->Array!{string} fail
        where result from str
    {
        var expression = try create(expr)
        return expression.grepAll(str)
    }

    // Returns where the first occurrence of the pattern is in the subject, from `start`.
    //
    // The offsets are byte offsets into `str`. The capture groups of that occurrence are
    // readable afterwards, like after any other successful match.
    mtd find(str: maybe string, start: u64 = 0)->struct { found: bool, span: Span }
        where .subject keeps str
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        var result: #returntype

        let subject = str orelse ""
        if start > subject.count
        {
            .clearMatchResult(subject)
            return result
        }

        if not .search(subject, start, false, false)
        {
            return result
        }

        result.found = true
        result.span  = .matchedSpan()
        return result
    }

    // Finds the first occurrence at or after `start` under a shared work and stack budget.
    //
    // Offsets and captures follow the ordinary `find`, but a repetition whose body can match
    // nothing ends here at its first empty turn, before the other branches of that body. The
    // search responds to cancellation of the current task and returns a distinct status when a
    // limit prevents an answer. Cancelled and exhausted searches clear the last match and its
    // captures.
    mtd find(str: maybe string, start: u64, budget: *RegExpSearchBudget)->struct { status: RegExpFindStatus, span: Span }
        where .subject keeps str
        where ends .backtracker
    {
        var result: #returntype
        let subject = str orelse ""
        .clearMatchResult(subject)
        if Swag.isCancelled()
        {
            result.status = .Cancelled
            return result
        }

        if not .compiled or start > subject.count or (.program.anchoredStart and start != 0)
        {
            return result
        }

        let hay   = cast([..] const u8, subject)
        let found = .backtracker.run(ref .program,
                                     hay,
                                     start,
                                     subject.count,
                                     .program.anchoredStart,
                                     false,
                                     budget.stepsRemaining,
                                     budget.stackEntries,
                                     interruptible: true)
        budget.stepsRemaining = .backtracker.budget
        if .backtracker.cancelled
        {
            result.status = .Cancelled
            return result
        }

        if .backtracker.exhausted
        {
            result.status = .Exhausted
            return result
        }

        if not found
        {
            return result
        }

        .keepSlots(.backtracker.slots.toSlice())
        return {status: .Match, span: .matchedSpan()}
    }

    // Returns where every occurrence of the pattern is in the subject, in order.
    //
    // The rule for empty occurrences is the one [[Core.Parser.RegExp.grepAll]] describes.
    mtd findAll(str: maybe string)->Array!{Span}
        where .subject keeps str
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        var result: #returntype

        let subject = str orelse ""
        var at      = .findAllFast(subject, ref result)

        while at <= subject.count
        {
            let step = .nextMatch(subject, at)
            if not step.found
            {
                break
            }

            result.add(step.span)
            at = step.next
        }

        return result
    }

    //
    // Capture groups.
    //

    // Returns what capture group `rank` matched in the last successful match.
    //
    // The result is empty when the group did not take part in the match. Group zero is the whole
    // match. The returned string points into the subject of that match.
    mtd getCapture(rank: u32)->string
    {
        let span = .captureSpan(rank)
        if not span.found
        {
            return ""
        }

        return .subject[span.span.start until span.span.end]
    }

    // Returns what the capture group called `name` matched in the last successful match.
    //
    // The result is empty when there is no such group or it did not take part in the match.
    mtd getCapture(name: string)->string
    {
        return .getCapture(.rankOf(name))
    }

    // Returns where capture group `rank` matched in the last successful match.
    mtd captureSpan(rank: u32)->struct { found: bool, span: Span }
    {
        var result: #returntype
        if not .matched
        {
            return result
        }

        // The whole match is always known, whether or not the pattern has capture groups.
        if rank == 0
        {
            return {true, .matchedSpan()}
        }

        let opening = 2 * cast(u64, rank)
        if opening + 1 >= .slots.count
        {
            return result
        }

        let start = .slots[opening]
        let end   = .slots[opening + 1]
        if start == Regex.NoSlot or end == Regex.NoSlot or end < start
        {
            return result
        }

        return {true, {start, end}}
    }

    // Returns what every capture group that took part in the last match matched, in order.
    //
    // A group that did not take part is left out, so the result is not indexed by group rank.
    mtd captures()->Array!{string}
    {
        var result: #returntype
        for rank in 1_u32 to .program.captureCount where .captureSpan(rank).found
        {
            result.add(.getCapture(rank))
        }

        return result
    }

    // Returns what capture group `idx` matched, the same as [[Core.Parser.RegExp.getCapture]].
    mtd opIndex(idx: u64)->string => .getCapture(cast(u32, idx))

    //
    // Rewriting.
    //

    // Returns the subject with every occurrence of the pattern replaced.
    //
    // In `replacement`, `$0` to `$9` stand for what that capture group matched, `${name}`
    // for what the group of that name matched, and `$$` for one dollar sign. A group that
    // did not take part in the occurrence contributes nothing.
    mtd replaceAll(str: maybe string, replacement: string)->String
        where .subject keeps str
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        var result: #returntype

        let subject = str orelse ""
        var at      = 0_u64
        var copied  = 0_u64

        // The replacement is expanded as each occurrence is found, because the group
        // references in it read the capture groups of that occurrence.
        while at <= subject.count
        {
            let step = .nextMatch(subject, at)
            if not step.found
            {
                break
            }

            result.append(subject[copied until step.span.start])
            .appendReplacement(ref result, subject, replacement)
            copied = step.span.end
            at     = step.next
        }

        result.append(subject[copied to])
        return result
    }

    // Returns the parts of the subject that the pattern separates.
    //
    // An occurrence of the pattern is the separator, so a subject with two occurrences yields
    // three parts, empty ones included. An occurrence that matches nothing separates nothing:
    // `a*` splits `baaac` into `b` and `c`. The returned strings point into `str`.
    mtd split(str: maybe string)->Array!{string}
        where result from str
        where .subject keeps str
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        var result: #returntype

        let subject = str orelse ""
        var at      = 0_u64

        for ref span in .findAll(str)
        {
            // An empty separator would only cut the subject into its scalar values.
            if span.end == span.start
            {
                continue
            }

            result.add(subject[at until span.start])
            at = span.end
        }

        result.add(subject[at to])
        return result
    }
}

// What one search for an occurrence established.
private struct SpanSearch
{
    found: bool     // Whether there is an occurrence, between 'start' and 'end'.
    quit:  bool     // Whether an automaton gave up, so that nothing is established.
    start: u64
    end:   u64
}

private impl RegExp
{
    mtd clearMatchResult(subject: string)
        where .subject keeps subject
    {
        .matched    = false
        .subject    = subject
        .matchStart = 0
        .matchEnd   = 0
    }

    // Sets up the scan for a literal every match must contain, when looking for it stops on
    // fewer offsets than looking for the bytes a match can begin with.
    //
    // It costs a third program — the pattern before that literal, reversed — because a hit
    // says where the middle of a match is, and the start has to be found by reading backwards
    // from there.
    mtd prepareInnerLiteral(ast: *Regex.Ast, expansionSteps: u64) fail
    {
        .useInner = false
        if .prefilter.complete or .program.anchoredStart
        {
            return
        }

        let inner = ast.extractInnerLiteral()
        if not inner.found
        {
            return
        }

        let scan = Regex.Prefilter.fromLiteral(inner.bytes.toSlice())

        // A hit on the inner literal costs a walk backwards and a second walk forwards, where
        // a hit on a starting byte costs one automaton step; the two are compared with that
        // difference in them.
        if scan.estimatedCost(Regex.InnerCandidateCost) >= .prefilter.estimatedCost(Regex.CandidateCost)
        {
            return
        }

        .innerScan   = scan
        .innerPrefix = try Regex.Program.compile(ast, true, inner.prefixRoot, expansionSteps)
        .useInner    = true

        // The instructions of the prefix come before the loop that skips to a later start.
        .innerAlphabet = {}
        for pc in .innerPrefix.startUnanchored
        {
            let kind = .innerPrefix.insts[pc].kind
            if kind == .ByteRange or kind == .ByteSet
            {
                .innerPrefix.addAcceptedBytes(pc, ref .innerAlphabet)
            }
        }
    }

    // Runs the engines over one subject and keeps what they found.
    //
    // The engines are tried from the fastest to the most general. A pattern that is one
    // literal string never reaches an automaton at all; anything else has its span found by
    // the two automata, and only a pattern with capture groups is then replayed by the
    // simulation over that span alone. The simulation runs over the whole subject only when
    // an automaton refuses it.
    mtd search(subject: string, start: u64, anchored, wholeSubject: bool)->bool
        where .subject keeps subject
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        .clearMatchResult(subject)

        if not .compiled
        {
            return false
        }

        let hay   = cast([..] const u8, subject)
        let limit = subject.count

        // Only the backtracker can run a backreference; every other pattern goes to an engine
        // that no subject can make explode.
        if .program.hasBackref
        {
            if not .backtracker.run(ref .program, hay, start, limit, anchored, wholeSubject)
            {
                return false
            }

            .keepSlots(.backtracker.slots.toSlice())
            return true
        }

        // An anchored search has one place to look, and the backtracking engine walks it
        // faster than the simulation does — four times faster on a line with capture groups,
        // because it follows one path instead of advancing every branch together. The
        // simulation, which no pattern can make explode, answers the rare one that exhausts
        // the budget given here. A loop that can turn on nothing goes to the simulation too: the
        // backtracker leaves it at the first empty turn, where the automata go on with the other
        // branches of its body, and the answer must not depend on the engine.
        if (anchored or wholeSubject) and .program.loopSlotCount == 0
        {
            const AnchoredBudgetBase = 4096_u64
            const AnchoredBudgetRate = 256_u64

            let budget = Math.min(AnchoredBudgetBase + AnchoredBudgetRate * limit, Regex.BacktrackBudget)
            if .backtracker.run(ref .program, hay, start, limit, true, wholeSubject, budget)
            {
                .keepSlots(.backtracker.slots.toSlice())
                return true
            }

            if not .backtracker.exhausted
            {
                return false
            }
        }

        if not wholeSubject
        {
            if .searchWithAutomata(hay, start, limit, anchored)
            {
                return true
            }

            if .automataAnswered
            {
                return false
            }
        }

        if not .vm.run(ref .program, hay, start, limit, anchored, wholeSubject)
        {
            return false
        }

        .keepSlots(.vm.matchSlots.toSlice())
        return true
    }

    // Keeps what a capture engine reported, and takes the span of the whole match out of it.
    mtd keepSlots(source: [..] const u64)
    {
        if source.count < 2
        {
            return
        }

        // The backtracker keeps the slots of its loops after those of the groups.
        let destination = .slots.toSlice()
        for ref slot, index in destination
        {
            deref slot = source[index]
        }

        .matchStart = destination[0]
        .matchEnd   = destination[1]
        .matched    = true
    }

    // Finds the span of the match with the vectorized scan and the two automata.
    //
    // Returns whether the whole search is settled. When an automaton gives up — a subject byte
    // it may not read, or a state cache that filled up — nothing is settled and the caller
    // falls back to the simulation.
    mtd searchWithAutomata(hay: [..] const u8, start, limit: u64, anchored: bool)->bool
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        .automataAnswered = false

        // A pattern that is nothing but a literal string is answered by the scan itself.
        if .prefilter.complete and .program.captureCount == 0 and not anchored
        {
            .automataAnswered = true

            let at = .prefilter.find(hay, start)
            if at >= limit
            {
                return false
            }

            .matchStart = at
            .matchEnd   = at + .prefilter.spanLength
            .matched    = true
            return true
        }

        let step = .spanAt(hay, start, limit, anchored)
        .automataAnswered = not step.quit
        if not step.found
        {
            return false
        }

        return .recordSpan(hay, step.start, step.end, limit)
    }

    // Finds the leftmost occurrence at or after 'at' the cheapest way the pattern allows.
    #[Swag.Inline]
    mtd spanAt(hay: [..] const u8, at, limit: u64, anchored: bool)->SpanSearch
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
    {
        // A pattern that can only match at the start of the subject is searched there and
        // nowhere else, whatever the caller asked for.
        if anchored or .program.anchoredStart
        {
            return foundSpan(at, .forwardDfa.searchAnchoredEnd(ref .program, hay, at, limit))
        }

        if .useInner
        {
            return .innerSpanAt(hay, at, limit)
        }

        // A scan that names the offsets a match can begin at answers the question the reverse
        // automaton is there for. It is worth it while the scan stops rarely enough that one
        // anchored attempt per hit costs less than the walk backwards it replaces.
        if .anchorOnCandidates
        {
            return .candidateSpanAt(hay, at, limit)
        }

        return .twoPassSpanAt(hay, at, limit)
    }

    // Reads forwards for the end of the leftmost occurrence, then backwards for its start.
    //
    // This is the search whose cost never exceeds the length of the subject, so the two
    // cheaper ones hand over to it when their attempts stop paying.
    mtd twoPassSpanAt(hay: [..] const u8, at, limit: u64)->SpanSearch
        where ends .forwardDfa
        where ends .reverseDfa
    {
        let forward = .forwardDfa.searchForward(ref .program, ref .prefilter, hay, at, limit)
        if forward.quit or not forward.found
        {
            return {quit: forward.quit}
        }

        let backward = .reverseDfa.searchReverse(ref .reverse, hay, at, forward.end)
        if backward.quit or not backward.found
        {
            return {quit: true}
        }

        return {found: true, start: backward.start, end: forward.end}
    }

    // Tries the pattern at each offset the scan names, reading forwards only.
    //
    // The offsets come in order, so the first one that matches is the leftmost match, and its
    // start is where the attempt began — nothing has to be read backwards to find it.
    mtd candidateSpanAt(hay: [..] const u8, at, limit: u64)->SpanSearch
        where ends .forwardDfa
        where ends .reverseDfa
    {
        var scanAt = at
        .forwardDfa.walked = 0

        while scanAt <= limit
        {
            let candidate = .prefilter.find(hay, scanAt)
            if candidate >= limit
            {
                break
            }

            // A scan that decides its own matches has already answered.
            if .prefilter.complete
            {
                return {found: true, start: candidate, end: candidate + .prefilter.spanLength}
            }

            let end = .forwardDfa.searchAnchoredEnd(ref .program, hay, candidate, limit)
            if end != Regex.NoOffset
            {
                return foundSpan(candidate, end)
            }

            // No match starts before the next offset, so the search over the rest does not
            // have to go back to where this one began.
            scanAt = candidate + 1
            if exceedsWalkBudget(.forwardDfa.walked, scanAt - at)
            {
                return .twoPassSpanAt(hay, scanAt, limit)
            }
        }

        return {}
    }

    // Looks for the literal every match must contain, and works outwards from each hit.
    //
    // A hit is only the middle of a possible match: reading backwards with the reversed
    // prefix gives the earliest offset a match could start at, and the ordinary forward
    // automaton then confirms it and finds the end. A hit that leads nowhere costs the two
    // short walks and the scan moves on.
    mtd innerSpanAt(hay: [..] const u8, at, limit: u64)->SpanSearch
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
    {
        var scanAt = at
        .forwardDfa.walked = 0
        .innerDfa.walked   = 0

        while scanAt <= limit
        {
            let candidate = .innerScan.find(hay, scanAt)
            if candidate >= limit
            {
                break
            }

            let backward = .innerDfa.searchReverse(ref .innerPrefix, hay, at, candidate)
            if backward.quit
            {
                return {quit: true}
            }

            if backward.found
            {
                let end = .forwardDfa.searchAnchoredEnd(ref .program, hay, backward.start, limit)
                if end == Regex.QuitOffset
                {
                    return {quit: true}
                }

                if end != Regex.NoOffset
                {
                    // The part before the literal may hold the literal too, and a match that
                    // goes through a later hit may then start further left. It cannot start
                    // beyond a byte that part of the pattern never consumes.
                    var leftmost = backward.start
                    while leftmost > at and .innerAlphabet.contains(hay[leftmost - 1])
                    {
                        leftmost -= 1
                    }

                    if leftmost != backward.start
                    {
                        return .twoPassSpanAt(hay, leftmost, limit)
                    }

                    return foundSpan(backward.start, end)
                }
            }

            scanAt = candidate + 1
            if exceedsWalkBudget(.forwardDfa.walked + .innerDfa.walked, scanAt - at)
            {
                return .twoPassSpanAt(hay, at, limit)
            }
        }

        return {}
    }

    // Keeps the span an automaton found, and replays the simulation over it when the pattern
    // has capture groups to report.
    mtd recordSpan(hay: [..] const u8, matchStart, matchEnd, limit: u64)->bool
        where ends .backtracker
        where ends .vm
    {
        if .program.captureCount != 0
        {
            // Over a span this short the backtracking engine is the faster way to read the
            // groups back, because it walks one path instead of every branch at once. It is
            // given a budget proportional to the span, and the simulation — which cannot
            // explode — answers the rare pattern that exhausts it.
            const ShortSpanBudgetBase = 4096_u64
            const ShortSpanBudgetRate = 64_u64

            let span = matchEnd - matchStart
            if span <= ShortSpanBudgetBase and .program.loopSlotCount == 0
            {
                let budget = ShortSpanBudgetBase + ShortSpanBudgetRate * span
                if .backtracker.run(ref .program, hay, matchStart, limit, true, false, budget)
                {
                    .keepSlots(.backtracker.slots.toSlice())
                    return true
                }
            }

            if not .vm.run(ref .program, hay, matchStart, limit, true, false)
            {
                .automataAnswered = false
                return false
            }

            .keepSlots(.vm.matchSlots.toSlice())
            return true
        }

        .matchStart = matchStart
        .matchEnd   = matchEnd
        .matched    = true
        return true
    }

    // Collects the occurrences the two automata can find on their own, and returns where the
    // ordinary search has to take over.
    //
    // Looking for every occurrence of a pattern is the one place where what a search costs
    // before it reads anything is paid over and over: a subject with two million occurrences
    // pays it two million times. This asks the two automata directly, so that a match costs
    // the two searches and nothing around them. Anything unusual — capture groups to fill, a
    // backreference, a scan that answers by itself, an automaton that gives up — is left to
    // the general path, which starts where this one stopped.
    mtd findAllFast(subject: string, out: *Array!{Span})->u64
        where .subject keeps subject
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends out
    {
        if not .compiled or .program.hasBackref or .program.captureCount != 0
        {
            return 0
        }

        if .prefilter.complete or .anchorOnCandidates or .program.anchoredStart
        {
            return 0
        }

        .clearMatchResult(subject)

        let hay   = cast([..] const u8, subject)
        let limit = subject.count

        // Occurrences are collected in batches: appending one at a time would put a container
        // call between every two matches, which on a subject with two million of them is a
        // tenth of the whole search.
        const BatchSize = 64_u64

        // How many offsets in a row may be tried and refused before the loop goes back to
        // reading forwards once and backwards once per match.
        const AnchoredMissBudget = 16_u32

        var batch: [BatchSize] Span
        var held = 0_u64
        var at   = 0_u64
        var quit = false

        var tryAnchored = not .useInner and not .prefilter.isEnabled()
        var misses      = 0_u32

        while at <= limit
        {
            var step: SpanSearch
            if tryAnchored
            {
                // With no scan to skip ahead with, trying the pattern at the offset itself is
                // the cheapest thing there is: a match found this way needs nothing read
                // backwards, since it starts where the attempt began. A pattern that matches
                // every few bytes — which is exactly the kind that has no usable scan — then
                // costs one search per match instead of two.
                let endOffset = .forwardDfa.searchAnchoredEnd(ref .program, hay, at, limit)
                if endOffset == Regex.NoOffset
                {
                    // Nothing here. Past a few offsets in a row, this is the wrong way to look
                    // and reading forwards once over the rest of the subject is cheaper.
                    misses += 1
                    if misses > AnchoredMissBudget
                    {
                        tryAnchored = false
                    }

                    if at >= limit
                    {
                        break
                    }

                    // One byte, not one scalar value: a pattern that matches the empty string
                    // matches it at every offset, including inside the encoding of a scalar
                    // value, and an unanchored search would find it there.
                    at += 1
                    continue
                }

                misses = 0
                step   = foundSpan(at, endOffset)
            }
            else
            {
                step = .spanAt(hay, at, limit, false)
            }

            if not step.found
            {
                quit = step.quit
                break
            }

            batch[held] = {step.start, step.end}
            held        += 1
            if held == BatchSize
            {
                out.add(batch[until held])
                held = 0
            }

            .matchStart = step.start
            .matchEnd   = step.end
            .matched    = true

            if step.end > step.start
            {
                at = step.end
                continue
            }

            // An empty occurrence must not be found again at the same place, and the next
            // offset is the next scalar value rather than the next byte.
            at = nextScalarOffset(hay, step.end)
        }

        if held != 0
        {
            out.add(batch[until held])
        }

        return quit ? at : limit + 1
    }

    // Finds the occurrence at or after 'at', and says where the search for the next one
    // resumes.
    //
    // An empty occurrence must not be found again where it was just found, and the offset it
    // resumes at is the next scalar value rather than the next byte: a match never starts
    // inside the encoding of one.
    mtd nextMatch(subject: string, at: u64)->struct { found: bool, span: Span, next: u64 }
        where .subject keeps subject
        where ends .backtracker
        where ends .forwardDfa
        where ends .innerDfa
        where ends .reverseDfa
        where ends .vm
    {
        var result: #returntype

        if not .search(subject, at, false, false)
        {
            return result
        }

        let span = .matchedSpan()
        result.found = true
        result.span  = span
        result.next  = span.end > span.start ? span.end : nextScalarOffset(cast([..] const u8, subject), span.end)
        return result
    }

    // The span of the whole match.
    mtd const matchedSpan()->Span
    {
        return {.matchStart, .matchEnd}
    }

    // The text of the whole match.
    mtd matchedText()->string => .subject[.matchStart until .matchEnd]

    // Returns the rank of the capture group called 'name', or `U32.Max`, the rank of no group.
    mtd const rankOf(name: string)->u32
    {
        for captureName, rank in .captureNames where captureName.toString() == name
        {
            return cast(u32, rank)
        }

        return Swag.U32.Max
    }

    // Appends what one capture group matched in 'subject', the subject of the last match.
    mtd appendCapture(dest: *String, subject: string, rank: u32)
        where ends dest
    {
        let captured = .captureSpan(rank)
        if captured.found
        {
            dest.append(subject[captured.span.start until captured.span.end])
        }
    }

    // Appends one replacement, expanding the group references it names. 'subject' is the one of the last match.
    mtd appendReplacement(dest: *String, subject, replacement: string)
        where ends dest
    {
        var i = 0_u64
        while i < replacement.count
        {
            let c = replacement[i]
            if c != '$' or i + 1 >= replacement.count
            {
                dest.append(c)
                i += 1
                continue
            }

            let next = replacement[i + 1]
            if next == '$'
            {
                dest.append('$'_u8)
                i += 2
                continue
            }

            if next >= '0' and next <= '9'
            {
                .appendCapture(dest, subject, cast(u32, (next - '0')))
                i += 2
                continue
            }

            if next == '{'
            {
                var j = i + 2
                while j < replacement.count and replacement[j] != '}'
                {
                    j += 1
                }

                if j < replacement.count
                {
                    .appendCapture(dest, subject, .rankOf(replacement[i + 2 until j]))
                    i = j + 1
                    continue
                }
            }

            dest.append(c)
            i += 1
        }
    }
}

// The offset of the scalar value that follows the one at 'at': a match never starts inside the
// encoding of one.
private func nextScalarOffset(hay: [..] const u8, at: u64)->u64
{
    var result = at + 1
    while result < hay.count and (hay[result] & 0xC0) == 0x80
    {
        result += 1
    }

    return result
}

// The outcome of an attempt anchored at one offset, from where the automaton says it ends.
#[Swag.Inline]
private func foundSpan(start, end: u64)->SpanSearch
{
    if end == Regex.QuitOffset
    {
        return {quit: true}
    }

    return {found: end != Regex.NoOffset, start: start, end: end}
}

// Whether the attempts around the hits of a scan have read too much for the distance the scan
// covered. Each attempt may read the whole subject, so without this bound a subject full of
// refused hits would cost the square of its length.
private func exceedsWalkBudget(walked, scanned: u64)->bool
{
    const WalkBudgetBase = 4096_u64
    const WalkBudgetRate = 4_u64
    return walked > WalkBudgetBase + WalkBudgetRate * scanned
}
