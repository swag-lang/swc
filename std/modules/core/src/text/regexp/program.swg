#global #[Swag.StrictSafety]
#global namespace Parser.Regex
#global internal

using Swag, Errors

// What one instruction of a compiled pattern does.
enum InstKind
{
    ByteRange     // Consumes one byte in '[lo, hi]', then continues at 'next'.
    ByteSet       // Consumes one byte belonging to the set 'slot', then continues at 'next'.
    Split         // Continues at 'next', or at 'alt' when that fails; 'next' has priority.
    Save          // Records the current offset in slot 'slot', then continues at 'next'.
    Assert        // Continues at 'next' only where the assertion holds.
    Backref       // Consumes what capture group 'slot' matched, then continues at 'next'.
    Match         // The pattern matched here.
}

// One instruction of a compiled pattern.
//
// The program is a byte machine, not a scalar-value one: a pattern that names scalar values
// compiles to the UTF-8 encodings of those values. Every engine then reads the subject one
// byte at a time, which is what makes a byte-indexed transition table — and the vectorized
// scans that feed it — possible.
struct Inst
{
    kind:      InstKind       // What the instruction does.
    lo:        u8             // ByteRange: first byte of the interval. Split with a slot: 1 when 'next' leaves the loop.
    hi:        u8             // ByteRange: last byte of the interval, included.
    assertion: AssertKind     // Assert: which assertion.
    next:      u32            // Where to continue.
    alt:       u32            // Split: the lower-priority branch.
    slot:      u32            // Save: a capture or loop slot. Split: a loop slot, or zero. Backref: the capture group.
}

// The bytes one 'ByteSet' instruction accepts, as a bit per byte.
//
// A class such as `\w` is four intervals, and writing it as four byte ranges makes every engine
// that walks branches try them one after another for every byte of the subject. One bit test
// answers the same question.
struct ByteBitmap
{
    words: [4] u64     // One bit per byte value, lowest value in the lowest bit.
}

impl ByteBitmap
{
    #[Swag.Inline]
    mtd add(value: u8) { .words[value >> 6] |= 1_u64 << (value & 63) }

    #[Swag.Inline]
    mtd const contains(value: u8)->bool => (.words[value >> 6] & (1_u64 << (value & 63))) != 0
}

// What a program can reach from some of its instructions without consuming a byte.
struct Closure
{
    reads:      Array!{u32}     // The instructions waiting for a byte.
    hasMatch:   bool            // Whether a match can end here.
    hasAssert:  bool            // Whether an assertion stands on the way.
    hasBackref: bool            // Whether a backreference does; nothing is followed beyond it.
}

// A compiled pattern, in the form every engine reads.
struct Program
{
    insts:           Array!{Inst}           // The instructions; an index into this is a program counter.
    byteSets:        Array!{ByteBitmap}     // The sets the 'ByteSet' instructions name.
    start:           u32                    // Entry point of a match anchored at the search offset.
    startUnanchored: u32                    // Entry point that first skips any number of bytes.
    matchPc:         u32                    // The single 'Match' instruction.
    captureCount:    u32                    // Number of capturing groups, not counting the whole match.
    slotCount:       u32                    // Number of capture slots, two per group.
    loopSlotCount:   u32                    // Number of loop slots, after the capture slots: one per loop that can turn on nothing.
    minLength:       u32                    // Shortest match, in bytes.
    anchoredStart:   bool                   // Whether every match must start at the beginning of the subject.
    expansionSteps:  u64                    // Remaining work allowed during program construction.
    hasBackref:      bool                   // Whether a backreference appears, which only the backtracker can run.
    hasAssert:       bool                   // Whether any zero-width assertion appears.
    hasWordAssert:   bool                   // Whether a word boundary appears, which reads the scalar values around a position.
    ignoreCase:      bool                   // Whether the pattern matches without case, which a backreference also obeys.
    reverse:         bool                   // Whether the program matches the subject read backwards.

    byteClass:      [256] u8     // Equivalence class of every byte, for the lazy automaton.
    classFirstByte: [256] u8     // One byte of each class, which stands for all of them.
    byteClassCount: u32          // Number of distinct byte classes.
}

impl Program
{
    // Compiles a pattern tree.
    //
    // The reverse form matches the same language read backwards; it exists so a search can
    // find where a match starts once the forward pass has found where it ends. It carries no
    // capture slots, since nothing reads captures from it.
    func compile(ast: *const Ast,
                 reverse: bool,
                 rootNode       = NoNode,
                 expansionSteps = Swag.U64.Max)->Program fail
    {
        var result: #returntype

        let entry = rootNode == NoNode ? ast.root : rootNode

        result.expansionSteps = expansionSteps
        result.reverse        = reverse
        result.captureCount   = ast.captureCount
        result.slotCount      = 2 * (ast.captureCount + 1)
        result.hasBackref     = ast.hasBackref
        result.ignoreCase     = ast.ignoreCase

        result.matchPc = try result.addInst({kind: .Match})

        var tail = result.matchPc
        if not reverse
        {
            tail = try result.addInst({kind: .Save, slot: 1, next: tail})
        }

        let body = try result.emit(ast, entry, tail)

        result.start = body
        if not reverse
        {
            result.start = try result.addInst({kind: .Save, slot: 0, next: body})
        }

        // The unanchored entry prefers entering the pattern over consuming one more byte,
        // which is what makes a search find the leftmost match rather than any match.
        let skip    = try result.addInst({kind: .Split, next: result.start})
        let anyByte = try result.addInst({kind: .ByteRange, lo: 0, hi: 0xFF, next: skip})
        result.insts[skip].alt = anyByte
        result.startUnanchored = skip

        result.anchoredStart = rootNode == NoNode and ast.startsAnchored()
        result.minLength     = ast.minLength(entry)
        result.computeByteClasses()

        return result
    }

    mtd chargeExpansion() fail
    {
        if not .expansionSteps
        {
            fail OverflowError{"regular expression exceeds the expansion budget"}
        }

        .expansionSteps -= 1
    }

    mtd addInst(inst: Inst)->u32 fail
        where ends .insts
    {
        try .chargeExpansion()
        .insts.add(inst)
        return cast(u32, .insts.count) - 1
    }

    // Emits the automaton for one node, continuing at 'next' once the node has matched.
    //
    // Emission runs backwards, from the end of the pattern towards its start, so every
    // instruction already knows where it continues and nothing has to be patched later. The
    // two repetition forms that need a cycle are the only exception.
    mtd emit(ast: *const Ast, node: u32, next: u32)->u32 fail
        where ends .byteSets
        where ends .insts
    {
        try .chargeExpansion()
        let current = ast.nodes[node]

        switch current.kind
        {
        case .Empty:
            return next

        case .Literal:
            return try .emitLiteral(current.value, next)

        case .Class:
            return try .emitClass(ref ast.classes[current.classIndex], next)

        case .Assert:

            // An assertion keeps its meaning in the reverse program: the reverse engines walk
            // the real subject backwards rather than a reversed copy of it, so a position is
            // the same position in both directions.
            .hasAssert = true
            let kind = current.assertion
            if kind == AssertKind.WordBoundary or kind == AssertKind.NotWordBoundary
            {
                .hasWordAssert = true
            }

            return try .addInst({kind: .Assert, assertion: kind, next: next})

        case .Backref:
            return try .addInst({kind: .Backref, slot: current.reference, next: next})

        case .Group:
            let child = ast.kids[current.first]
            if current.capture == 0 or .reverse
            {
                return try .emit(ast, child, next)
            }

            let close = try .addInst({kind: .Save, slot: 2 * current.capture + 1, next: next})
            let inner = try .emit(ast, child, close)
            return try .addInst({kind: .Save, slot: 2 * current.capture, next: inner})

        case .Concat:
            let items = ast.children(current)
            var tail  = next
            for i in items.count
            {
                tail = try .emit(ast, items[.emitRank(i, items.count)], tail)
            }

            return tail

        case .Alternate:

            // The branches are tried in order, so the chain of splits keeps their order.
            var entry = NoNode
            for child in ast.children(current).reversed()
            {
                entry = try .addBranch(try .emit(ast, child, next), entry)
            }

            return entry

        case .Repeat:
            return try .emitRepeat(ast, node, next)
        }
    }

    // Which of 'count' consecutive items is emitted at step 'index'. Emission runs from the end
    // of what is matched to its start, and the reverse program reads the subject the other way.
    mtd const emitRank!{T}(index, count: T)->T => .reverse ? index : count - 1 - index

    // Puts one more branch in front of an alternation; 'NoNode' stands for an empty one.
    mtd addBranch(branch, others: u32)->u32 fail
        where ends .insts
    {
        return others == NoNode ? branch : try .addInst({kind: .Split, next: branch, alt: others})
    }

    // Emits one scalar value as the bytes of its UTF-8 encoding.
    mtd emitLiteral(value: rune, next: u32)->u32 fail
        where ends .insts
    {
        var sequence: ByteSequence
        sequence.count = Utf8.encodeRune(sequence.lo, value)
        sequence.hi    = sequence.lo
        return try .emitSequence(sequence, next)
    }

    // Emits one class as the alternation of the byte sequences that encode it.
    //
    // The one-byte sequences — the ASCII part of the class — are not part of that alternation:
    // they become one set instruction, so that reading a byte against them costs one bit test
    // whatever the class looks like.
    mtd emitClass(value: *const RuneClass, next: u32)->u32 fail
        where ends .byteSets
        where ends .insts
    {
        var sequences: Array!{ByteSequence}
        for ref r in value.ranges
        {
            appendUtf8Sequences(ref sequences, r.lo, r.hi)
        }

        if sequences.isEmpty()
        {
            // A class matching nothing: a byte range that no byte satisfies.
            return try .addInst({kind: .ByteRange, lo: 1, hi: 0, next: next})
        }

        var single: ByteBitmap
        var singles = 0_u32
        var longer: Array!{ByteSequence}

        for ref seq in sequences
        {
            if seq.count != 1
            {
                longer.add(seq)
                continue
            }

            singles += 1
            for byte in seq.lo[0] to seq.hi[0]
            {
                single.add(byte)
            }
        }

        var entry = NoNode
        for ref sequence in longer.reversed()
        {
            entry = try .addBranch(try .emitSequence(sequence, next), entry)
        }

        if singles == 0
        {
            return entry
        }

        // One interval is a byte range, which every engine reads without a table.
        if sequences.count == 1
        {
            return try .emitSequence(sequences[0], next)
        }

        .byteSets.add(single)
        let ascii = try .addInst({kind: .ByteSet, slot: cast(u32, .byteSets.count) - 1, next: next})
        return try .addBranch(ascii, entry)
    }

    mtd emitSequence(sequence: ByteSequence, next: u32)->u32 fail
        where ends .insts
    {
        var pc = next
        for i in sequence.count
        {
            let rank = .emitRank(i, sequence.count)
            pc = try .addInst({kind: .ByteRange, lo: sequence.lo[rank], hi: sequence.hi[rank], next: pc})
        }

        return pc
    }

    // Emits a repetition. The counted forms unroll, which is what keeps the machine free of
    // counters: a program is a graph of positions, and every engine is a walk over it.
    mtd emitRepeat(ast: *const Ast, node: u32, next: u32)->u32 fail
        where ends .byteSets
        where ends .insts
    {
        let current = ast.nodes[node]
        let child   = ast.kids[current.first]
        let greedy  = current.greedy

        if current.maxCount == RepeatInfinite
        {
            // A body that can match nothing can come back to the decision without reading a byte. The
            // backtracker leaves the loop there: its slot holds the offset where the body was entered
            // last. The other engines visit an instruction once per offset, so they need no slot.
            let turnsOnNothing = ast.minLength(child) == 0
            var slot = 0_u32
            if turnsOnNothing
            {
                slot = .slotCount + .loopSlotCount
                .loopSlotCount += 1
            }

            let split = try .addInst({kind: .Split, slot: slot, lo: greedy ? 0 : 1})
            let body  = try .emit(ast, child, split)
            .setSplit(split, body, next, greedy)

            var entry = body
            if turnsOnNothing and greedy
            {
                entry = try .addInst({kind: .Save, slot: slot, next: body})
            }

            // The loop decides before its body when nothing is required. Otherwise its body is
            // the last required copy, preceded by the others.
            if current.minCount == 0
            {
                // A greedy body that prefers to match nothing keeps this priority over its other
                // branches only when a decision of its own follows it.
                return entry == body ? split : try .addInst({kind: .Split, next: entry, alt: next})
            }

            for _ in current.minCount - 1
            {
                entry = try .emit(ast, child, entry)
            }

            return entry
        }

        // A bounded form: the optional copies first, nested so that leaving one leaves them
        // all, then the required ones in front.
        var tail = next
        for _ in current.maxCount - current.minCount
        {
            let body  = try .emit(ast, child, tail)
            let split = try .addInst({kind: .Split})
            .setSplit(split, body, next, greedy)
            tail = split
        }

        for _ in current.minCount
        {
            tail = try .emit(ast, child, tail)
        }

        return tail
    }

    // Points a split at its two branches, in the order the repetition prefers.
    mtd setSplit(split, taken, skipped: u32, greedy: bool)
    {
        if greedy
        {
            .insts[split].next = taken
            .insts[split].alt  = skipped
        }
        else
        {
            .insts[split].next = skipped
            .insts[split].alt  = taken
        }
    }

    // The byte string every match must begin with, when there is one.
    //
    // Walking the compiled program rather than the pattern finds the prefix whatever spelling
    // produced it. 'complete' says the program holds nothing but that string, and a scan for
    // it is then the whole search.
    mtd const startingLiteral()->struct { bytes: Array!{u8}, complete: bool }
    {
        const LongestUsefulLiteral = 64_u64

        var result: #returntype
        var pc        = .start
        var sawAssert = false

        for
        {
            let inst = .insts[pc]
            switch inst.kind
            {
            case .Save:
                pc = inst.next

            case .Assert:

                // The literal is still required, but a hit is no longer a whole match on its
                // own: the assertion has to hold too.
                sawAssert = true
                pc        = inst.next

            case .ByteRange:
                if inst.lo != inst.hi
                {
                    return result
                }

                result.bytes.add(inst.lo)
                if result.bytes.count >= LongestUsefulLiteral
                {
                    return result
                }

                pc = inst.next

            case .Match:
                result.complete = not sawAssert
                return result

            default:
                return result
            }
        }

        return result
    }

    // Whether every match is a fixed sequence of byte sets, and what those sets are.
    //
    // `(?i)sherlock` is one: eight offsets, each accepting one letter in either case, and
    // nothing else. So is `\d{4}-\d{2}-\d{2}`. A pattern shaped like that needs no automaton
    // at all — checking the bytes against the sets decides a match — which is what turns a scan
    // that stops fifty thousand times into a scan that answers fifty thousand times.
    //
    // The shape is recognized on the compiled program: at every offset the byte reads must all
    // continue at the same place, so that what one offset accepts never constrains another.
    // `ab|cd` fails that test, which is why it is not enough to collect the sets.
    mtd const fixedSetSequence(sets: *Array!{ByteSet}, maxLength: u32)->bool
        where ends sets
    {
        var root = .start
        for depth in 0 to maxLength
        {
            // Past an assertion or a backreference, the shape is not a plain chain of bytes.
            let closure = .closeOver([root])
            if closure.hasAssert or closure.hasBackref
            {
                return false
            }

            // The end of the chain: nothing left to read, and a match is what is left.
            let reachable = ref closure.reads
            if closure.hasMatch
            {
                return reachable.isEmpty() and depth > 0
            }

            if reachable.isEmpty() or depth == maxLength
            {
                return false
            }

            // Every byte read here has to continue at the same place, or one offset would
            // depend on what another accepted.
            root = .insts[reachable[0]].next
            var set: ByteSet
            for pc in reachable
            {
                if .insts[pc].next != root
                {
                    return false
                }

                .addAcceptedBytes(pc, ref set)
            }

            sets.add(set)
        }

        return false
    }

    // What every match must hold at each of its first offsets.
    //
    // Depth zero is the set of bytes a match can begin with, depth one what must follow it, and
    // so on. A scan is free to look at any one of those offsets, which is what saves a pattern
    // whose first byte is common but whose third is not.
    //
    // The walk stops as soon as a match can end, or as soon as a backreference appears: past
    // that point there is nothing every match must hold.
    mtd const collectPositionSets(maxDepth: u32)->Array!{ByteSet}
    {
        var result: #returntype
        var roots:  Array!{u32}
        roots.add(.start)

        for _ in maxDepth
        {
            let closure = .closeOver(roots.toSlice())
            if closure.hasMatch or closure.hasBackref or closure.reads.isEmpty()
            {
                break
            }

            var set: ByteSet
            roots.clear()
            for pc in closure.reads
            {
                .addAcceptedBytes(pc, ref set)
                roots.add(.insts[pc].next)
            }

            result.add(set)
        }

        return result
    }

    // Follows a set of program counters through everything that consumes nothing.
    mtd const closeOver(roots: [..] const u32)->Closure
    {
        var result: #returntype
        var stack:  Array!{u32}
        var seen:   Array!{bool}
        stack.add(roots)
        seen.resize(.insts.count)

        while not stack.isEmpty()
        {
            let pc = stack.popBack()
            if seen[pc]
            {
                continue
            }

            seen[pc] = true

            let inst = .insts[pc]
            switch inst.kind
            {
            case .Split:
                stack.add(inst.next)
                stack.add(inst.alt)

            case .Save:
                stack.add(inst.next)

            case .Assert:
                result.hasAssert = true
                stack.add(inst.next)

            case .ByteRange, .ByteSet:
                result.reads.add(pc)

            case .Backref:
                result.hasBackref = true

            case .Match:
                result.hasMatch = true
            }
        }

        return result
    }

    // Groups the bytes that every instruction treats identically.
    //
    // The lazy automaton indexes its transitions by class rather than by byte, so a pattern
    // over a handful of letters needs a row of five entries instead of one of 256. The
    // assertions take part too: a byte that a word boundary or a line assertion tells apart
    // from its neighbour cannot share its class.
    mtd computeByteClasses()
    {
        // Whether each byte is told apart from the one before it. The last entry is the end of
        // an interval that reaches the last byte.
        var boundary: [257] bool

        for ref inst in .insts
        {
            if inst.kind == .ByteRange
            {
                boundary[inst.lo] = true
                boundary[cast(u32, inst.hi) + 1] = true
            }
            else if inst.kind == .ByteSet
            {
                let set = ref .byteSets[inst.slot]
                for b in 1_u32 until 256 where set.contains(cast(u8, b)) != set.contains(cast(u8, (b - 1)))
                {
                    boundary[b] = true
                }
            }
        }

        if .hasWordAssert
        {
            for b in 1_u32 until 256 where isWordByte(cast(u8, b)) != isWordByte(cast(u8, (b - 1)))
            {
                boundary[b] = true
            }
        }

        if .hasAssert
        {
            const NewLineByte = cast(u32, '\n')
            boundary[NewLineByte]     = true
            boundary[NewLineByte + 1] = true
        }

        var current = 0_u8
        for b in 256
        {
            if b != 0 and boundary[b]
            {
                current += 1
                .classFirstByte[current] = cast(u8, b)
            }

            .byteClass[b] = current
        }

        .byteClassCount = cast(u32, current) + 1
    }
}

// Whether the byte-reading instruction at one program counter accepts one byte.
impl Program
{
    #[Swag.Inline]
    mtd const acceptsByte(pc: u32, value: u8)->bool
    {
        if .insts[pc].kind == InstKind.ByteSet
        {
            return .byteSets[.insts[pc].slot].contains(value)
        }

        return value >= .insts[pc].lo and value <= .insts[pc].hi
    }

    // Adds every byte one instruction accepts to a set.
    //
    // An interval is walked over its own bounds rather than over all two hundred and
    // fifty-six byte values: compiling a pattern asks this once per offset per instruction,
    // and a literal of eight characters was paying two thousand answers for eight bytes.
    mtd const addAcceptedBytes(pc: u32, set: *ByteSet)
    {
        let inst = .insts[pc]
        if inst.kind == InstKind.ByteRange
        {
            for value in inst.lo to inst.hi
            {
                set.add(value)
            }

            return
        }

        for b in 256 where .byteSets[inst.slot].contains(cast(u8, b))
        {
            set.add(cast(u8, b))
        }
    }
}

// Whether one byte is a word byte, which is what a word boundary reads on the ASCII range.
#[Swag.Inline]
func isWordByte(value: u8)->bool
{
    return (value >= 'a' and value <= 'z') or
           (value >= 'A' and value <= 'Z') or
           (value >= '0' and value <= '9') or
           value == '_'
}

// Whether one assertion holds at one offset of the subject.
//
// A word boundary reads scalar values, not bytes: the letters outside ASCII are word
// characters, so `\bcat\b` must not match inside a word that begins with one.
func assertionHolds(kind: AssertKind, hay: [..] const u8, pos: u64)->bool
{
    let count = hay.count

    switch kind
    {
    case .StartText: return pos == 0
    case .EndText:   return pos == count
    case .StartLine: return pos == 0 or hay[pos - 1] == '\n'
    case .EndLine:   return pos == count or hay[pos] == '\n'
    case .WordBoundary, .NotWordBoundary: break
    }

    // Neither of the two holds inside the encoding of a scalar value.
    if isInsideEncoding(hay, pos)
    {
        return false
    }

    var beforeIsWord = false
    if pos > 0
    {
        let before = Utf8.decodeLastRune(hay[until pos])
        beforeIsWord = Unicode.isWord(before.c)
    }

    var afterIsWord = false
    if pos < count
    {
        let after = Utf8.decodeRune(hay[pos to])
        afterIsWord = Unicode.isWord(after.c)
    }

    return (beforeIsWord != afterIsWord) == (kind == .WordBoundary)
}

// Whether an offset falls between two bytes that encode one scalar value.
func isInsideEncoding(hay: [..] const u8, pos: u64)->bool
{
    const LongestEncoding = 4_u64

    var back = 0_u64
    while back < LongestEncoding and back <= pos and pos - back < hay.count
    {
        if (hay[pos - back] & 0xC0) != 0x80
        {
            return back != 0 and Utf8.decodeRune(hay[pos - back to]).eat > back
        }

        back += 1
    }

    return false
}

// One UTF-8 encoding shape: up to four byte intervals, read in order.
struct ByteSequence
{
    lo:    [4] u8     // First byte accepted at each position.
    hi:    [4] u8     // Last byte accepted at each position.
    count: u32        // Number of byte positions.
}

// Splits a scalar-value interval into the byte-interval sequences that encode exactly it.
//
// This is what makes a byte machine able to match Unicode: `[é-ÿ]` is not a byte interval,
// but it is a small alternation of them. The split is the classic one — cut at every length
// boundary, then at every position where the trailing bytes do not span their whole range.
func appendUtf8Sequences(out: *Array!{ByteSequence}, lowValue, highValue: rune)
    where ends out
{
    var lo = lowValue
    var hi = highValue

    if lo > hi
    {
        return
    }

    // Surrogates have no UTF-8 encoding, so no sequence may cover them.
    const SurrogateLow  = 0xD800_rune
    const SurrogateHigh = 0xDFFF_rune
    if lo <= SurrogateHigh and hi >= SurrogateLow
    {
        if lo < SurrogateLow
        {
            appendUtf8Sequences(out, lo, SurrogateLow - 1)
        }

        if hi > SurrogateHigh
        {
            appendUtf8Sequences(out, SurrogateHigh + 1, hi)
        }

        return
    }

    // Split where the encoded length changes.
    const Bounds: [3] rune = [0x7F, 0x7FF, 0xFFFF]
    for bound in Bounds
    {
        if lo <= bound and hi > bound
        {
            appendUtf8Sequences(out, lo, bound)
            appendUtf8Sequences(out, bound + 1, hi)
            return
        }
    }

    // Split until every trailing byte of the interval spans its whole range, which is what
    // lets one sequence of independent byte intervals describe the whole interval.
    for i in 1_u32 until encodedLength(lo)
    {
        let mask = (1_rune << (6 * i)) - 1
        if (lo & ~mask) == (hi & ~mask)
        {
            continue
        }

        if (lo & mask) != 0
        {
            appendUtf8Sequences(out, lo, lo | mask)
            appendUtf8Sequences(out, (lo | mask) + 1, hi)
            return
        }

        if (hi & mask) != mask
        {
            appendUtf8Sequences(out, lo, (hi & ~mask) - 1)
            appendUtf8Sequences(out, hi & ~mask, hi)
            return
        }
    }

    var seq: ByteSequence
    seq.count = Utf8.encodeRune(seq.lo, lo)
    discard Utf8.encodeRune(seq.hi, hi)
    out.add(seq)
}

// Number of bytes the UTF-8 encoding of one scalar value takes.
func encodedLength(value: rune)->u32
{
    if value <= 0x7F
    {
        return 1
    }

    if value <= 0x7FF
    {
        return 2
    }

    if value <= 0xFFFF
    {
        return 3
    }

    return 4
}
