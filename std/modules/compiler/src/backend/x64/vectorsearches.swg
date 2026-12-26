#global internal
#global namespace X64

using Core

// Looks for the first or the last of the greatest or least elements of an array.
struct Search
{
    best:       u32      // Total that holds the element
    value:      u32      // Operation that reads the elements
    mask:       u32      // Operation that compares them with the best one
    isInverse:  bool     // The mask holds the opposite
    isMax:      bool
    isLast:     bool     // Equal elements replace each other
    isFound:    bool     // The best element is updated, so the fields above are final
    isSigned:   bool
    isDirected: bool     // The next field is known
    isFlipped:  bool     // An element is taken when the comparison is false
    index:      u32 = NoValue     // Accumulator of the iterations
}

// Finds the greatest or the least element of an array, and where it is.
//
// The lanes keep their best element and its iteration, and the end of the loop chooses between them.
private impl Vectorizer
{
    // Starts the search of the greatest or least element, for a comparison with the best one so far.
    mtd startSearch(compare: *const Inst, left, right: Fact, at: u32)->Fact
    {
        let isBestLeft = left.kind == .Partial
        let isStrict   = compare.op == .LtS or compare.op == .LtU or compare.op == .LtF
        let isLast     = compare.op == .LeS or compare.op == .LeU or compare.op == .LeF
        let partial    = isBestLeft ? left : right
        let type       = compare.type
        if .fields > 1 or
           not (isStrict or isLast) or
           sizeLog2(type) < 2 or
           (type == .I64 and (compare.op == .LtU or compare.op == .LeU)) or
           .totals[partial.index].phase != 0 or
           .totals[partial.index].kind != .Sum
        {
            return Fact{}
        }

        let value = .operand(isBestLeft ? compare.b : compare.a, type, at)
        if value == NoValue
        {
            return Fact{}
        }

        let best    = .totals[partial.index].op
        let isFirst = isBestLeft != ((compare.flags & .Swapped) == .Swapped)
        var isOpposite: bool
        let mask    = .compareOp(compare.op, type, isFirst ? best : value, isFirst ? value : best, ref isOpposite)
        if mask == NoValue
        {
            return Fact{}
        }

        .totals[partial.index].kind   = .Best
        .totals[partial.index].search = cast(u32, .searches.count)
        .searches.add(Search{
            best: partial.index,
            value: value,
            mask: mask,
            isInverse: isOpposite,
            isSigned: compare.op == .LtS or compare.op == .LeS,
            isMax: isFirst,
            isLast: isLast})
        return Fact{kind: .Search, index: cast(u32, .searches.count - 1)}
    }

    // Classifies the choice between an element and the best one so far, or between their positions.
    mtd classifySearch(inst: *const Inst, condition: Fact, at: u32)->bool
    {
        let search    = ref .searches[condition.index]
        let left      = .factOf(inst.a, at)
        let right     = .factOf(inst.b, at)
        let isOldLeft = left.kind == .Partial
        if isOldLeft == (right.kind == .Partial)
        {
            return false
        }

        // An element that is not ordered is never taken.
        let isFlipped = isOldLeft != ((inst.flags & .Invert) == .Invert)
        let old       = isOldLeft ? left : right
        let new       = isOldLeft ? right : left
        let best      = ref .body().vectorOps[.totals[search.best].op]
        let type      = best.type
        if (isFlipped and isFloat(type)) or
           (search.isDirected and isFlipped != search.isFlipped) or
           old.phase != 0 or
           .totals[old.index].phase != 0
        {
            return false
        }

        search.isDirected = true
        search.isFlipped  = isFlipped
        let total = ref .totals[old.index]
        if old.index == search.best
        {
            if new.kind != .Vector or
               new.isMask or
               new.index != search.value or
               inst.type != type or
               search.isFound
            {
                return false
            }

            search.isFound   = true
            search.isInverse = search.isInverse != isFlipped
            search.isMax     = search.isMax != isFlipped
            search.isLast    = search.isLast != isFlipped
            let code = extremumCodeOf(type, search.isSigned, search.isMax)
            best.code = code

            // The lanes also remember the iteration, to know which of them won.
            let whole  = integerOf(sizeLog2(type))
            let number = .addOp(VectorOp{shape: .Index, type: whole})
            search.index = .addOp(VectorOp{shape: .Accumulator, type: whole})
            if type == .I32
            {
                // The extremum itself does not depend on which of equal elements wins.
                discard .addOp(VectorOp{shape: .Accumulate, type: type, code: code, a: total.op, b: search.value})
            }
            else
            {
                .keep(total.op, search.value, search)
            }

            .keep(search.index, number, search)
            .mostCount = Math.min(.mostCount, cast(u64, Swag.S32.Max))
        }
        else
        {
            if (new.kind != .Linear and new.kind != .Invariant) or
               total.kind != .Sum or
               (inst.type != .I32 and inst.type != .I64)
            {
                return false
            }

            total.kind   = .Position
            total.search = condition.index
            total.linear = isOldLeft ? inst.b : inst.a
        }

        total.phase = 1
        .setPartial(inst.dst, old.index, 1)
        return true
    }

    // Makes `total` take the lanes of `value` where `search` finds a better element.
    mtd keep(total, value: u32, search: *const Search)
    {
        let type = .body().vectorOps[total].type
        discard .addOp(VectorOp{shape: .Keep, type: type, isSigned: search.isInverse, a: total, b: value, c: search.mask})
    }

    // Gives `total` what it held in iteration `at`, which a search chose.
    mtd writePosition(total: *const Accumulated, at: u32)
    {
        // A negative number tells that no element was better than the first best one.
        let type    = .body().values[total.value].type
        let isFound = .compute(.Ne, .I8, at, NoValue, Swag.U64.Max)
        .lastInst().type = .I32

        var chosen = .startOf(total.linear)
        let step   = .facts[total.linear].step
        if .facts[total.linear].kind == .Linear
        {
            let count = type == .I64 ? .extend(Known{value: at}, false) : Known{value: at}
            chosen = .binary(.Add, type, chosen, .binary(.Mul, type, count, constant(type, cast #bit(u64, step))))
        }

        .body().values[total.value].defs += 1
        .emit(Inst{
            op: .Select,
            type: type,
            dst: total.value,
            a: .valueOf(chosen, type),
            b: total.value,
            c: isFound.value})
    }
}
