#global internal

using Core

// Names what an address starts from.
private enum NameKind: u8
{
    Unknown       // Nothing, which is equal to nothing
    Number        // Zero: the offset is the number
    Register      // The values that several instructions write, at their index
    Global        // The data of the module
    Slot          // Stack variable `index`
    Parameter     // What parameter `index` was when the function started
    Word          // What the memory held at `offset` after name `parent` when the function started
    Made          // What instruction `index` gave the last time
    Fresh         // The same, for memory that nothing else shows
    Failed        // What a call that always fails left where its error is, which is not null
    Meet          // What the paths to block `index` bring for the word at `offset` after name `parent`
}

private struct ReleaseName
{
    kind:   NameKind
    parent: u32
    index:  u32
    offset: u64
}

// Number of hashes of the first names, a power of two.
private const FirstHashes = 64_u64

private func hashOf(name: ReleaseName)->u32
{
    const Prime = 0x9E37_79B1_u32
    var hash = cast(u32, cast(u8, name.kind)) + #wrap name.parent * #wrap Prime
    hash = (hash ^ name.index) * #wrap Prime
    hash = (hash ^ cast #wrap (u32, name.offset)) * #wrap Prime
    return hash >> 8
}

// Names that always exist, by index.
private const UnknownName  = 0_u32
private const NumberName   = 1_u32
private const RegisterName = 2_u32
private const GlobalName   = 3_u32

// Holds a value: a name, and the bytes after it.
private struct NamedValue
{
    name:    u32
    isLoose: bool     // The offset is not known
    canNull: bool     // On some paths it is null in place of this
    offset:  u64
}

impl NamedValue
{
    func opEquals(me, other: NamedValue)->bool
    {
        return .name == other.name and
               .offset == other.offset and
               .isLoose == other.isLoose and
               .canNull == other.canNull
    }

    mtd const after(offset: u64)->NamedValue => .isLoose ? me : {name: .name, canNull: .canNull, offset: .offset + #wrap offset}
    mtd const isNull()->bool => .name == NumberName and .offset == 0 and not .isLoose
}

// Holds what the 8 bytes at a place are.
private struct NamedWord
{
    name:   u32
    offset: u64
    value:  NamedValue
}

// Holds bytes that were written after the start of the function.
private struct WrittenBytes
{
    name:   u32
    offset: u64
    size:   u64     // Zero when any byte after the name can be
}

private enum ReleaseState: u8
{
    Null     // The address is null on this path, and a release of it does nothing
    Released
    Maybe     // Only some of the paths released it
}

private struct ReleasedBlock
{
    name:     u32
    state:    ReleaseState
    position: u32      // Where it was released
    isOwned:  bool     // The value that owned it released it, and any view of it ended then
}

// Tells the stack variables and the parameters whose address something else can have, one bit for each.
private struct ExposedPlaces
{
    bits: Array!{u64}     // Those of the stack variables are the even ones
}

private impl ExposedPlaces
{
    mtd const hasSlot(index: u32)->bool  => .has(index * 2)
    mtd const hasParam(index: u32)->bool => .has(index * 2 + 1)
    mtd addSlot(index: u32) { .add(index * 2) }
    mtd addParam(index: u32) { .add(index * 2 + 1) }

    mtd const has(place: u32)->bool => place / 64 < .bits.count and .bits[place / 64] >> (place % 64) & 1 != 0

    mtd add(place: u32)
    {
        .bits.growResize(place / 64 + 1)
        .bits[place / 64] |= 1_u64 << (place % 64)
    }

    // Adds those of another set. Returns whether there was a new one.
    mtd addAll(other: *const ExposedPlaces)->bool
    {
        .bits.growResize(other.bits.count)
        var isNew = false
        for bits, i in other.bits where bits & ~.bits[i] != 0
        {
            .bits[i] |= bits
            isNew    = true
        }

        return isNew
    }
}

// Holds what is known at one place of a function, on every path that reaches it.
private struct ReleaseFacts
{
    words:    Array!{NamedWord}
    released: Array!{ReleasedBlock}
    writes:   Array!{WrittenBytes}
    exposed:  ExposedPlaces
    isWild:   bool     // Anything outside of the function can have been written
    isSet:    bool
}

impl ReleaseFacts
{
    mtd clear()
    {
        .words.clear()
        .released.clear()
        .writes.clear()
        .exposed.bits.clear()
        .isWild = false
        .isSet  = false
    }

    mtd copyFrom(other: *const ReleaseFacts)
    {
        .clear()
        .words.add(other.words.toSlice())
        .released.add(other.released.toSlice())
        .writes.add(other.writes.toSlice())
        .exposed.bits.add(other.exposed.bits.toSlice())
        .isWild = other.isWild
        .isSet  = true
    }

    // Returns the place of a word, or the number of words. It is looked for at `hint` first.
    mtd const find(name: u32, offset: u64, hint = Swag.U64.Max)->u64
    {
        if hint < .words.count and .words[hint].name == name and .words[hint].offset == offset
        {
            return hint
        }

        for ref word, i in .words where word.name == name and word.offset == offset
        {
            return i
        }

        return .words.count
    }

    mtd const stateOf(name: u32)->maybe *const ReleasedBlock
    {
        for ref item in .released where item.name == name
        {
            return item
        }

        return null
    }

    mtd mark(name: u32, state: ReleaseState, position: u32, isOwned = false)
    {
        for ref item in .released where item.name == name
        {
            deref item = {name, state, position, isOwned}
            return
        }

        .released.add(ReleasedBlock{name, state, position, isOwned})
    }

    mtd addWrite(write: WrittenBytes)
    {
        // Past this number, everything is taken as written.
        const MaxWrites = 16
        if .isWild
        {
            return
        }

        for ref item in .writes where item.name == write.name and (item.size == 0 or item.offset == write.offset and item.size == write.size)
        {
            return
        }

        if .writes.count == MaxWrites
        {
            .isWild = true
            .writes.clear()
            return
        }

        .writes.add(write)
    }
}

// The addresses that a caller can follow from a parameter, or from the data of the module.
private const MaxSteps = 3

// Names a value for the callers of a function: what is read, one address after the other, from a first one.
struct ReleasePath
{
    param:   u32     // Index of the parameter, or `NoValue` for the data of the module
    count:   u32
    isOwned: bool     // The field that holds the last address has `Swag.Owns`
    offsets: [MaxSteps] u64
}

struct PathWrite
{
    path:   ReleasePath
    offset: u64
    size:   u64
}

// Holds what a function writes in the new block that it returns.
struct HeldWord
{
    offset: u64             // In the block
    path:   ReleasePath     // What leads to the value
    after:  u64             // Bytes from there to the value
}

// Tells what a field that led to a released block holds when a function ends.
enum StaleState: u8
{
    Same      // Still the address of the block
    Maybe     // This address, or null on some paths
    Null
}

// Holds a field that a function wrote, and that led to a block that it released.
struct StaleWord
{
    path:   ReleasePath     // What the field is after
    offset: u64
    state:  StaleState
}

// Tells what a function does with the memory of its callers.
struct ReleaseSummary
{
    isKnown:  bool
    releases: Array!{ReleasePath}     // Addresses that are released on every path, unless they are null
    writes:   Array!{PathWrite}
    exposed:  Array!{u32}     // Parameters whose address can be kept
    isWild:   bool            // It can write anywhere
    isFresh:  bool            // Its result is a new block
    hasPath:  bool            // Its result is what `result` leads to
    isNever:  bool            // No path to its end is known yet
    result:   ReleasePath
    after:    u64     // Bytes from there to the result
    held:     Array!{HeldWord}     // What a new block leads to, among what the caller gave
    stale:    Array!{StaleWord}
}

impl ReleasePath
{
    func opEquals(me, other: ReleasePath)->bool
    {
        if .param != other.param or .count != other.count or .isOwned != other.isOwned
        {
            return false
        }

        for i in .count where .offsets[i] != other.offsets[i]
        {
            return false
        }

        return true
    }
}

impl PathWrite
{
    func opEquals(me, other: PathWrite)->bool => .path == other.path and .offset == other.offset and .size == other.size
}

impl HeldWord
{
    func opEquals(me, other: HeldWord)->bool => .path == other.path and .offset == other.offset and .after == other.after
}

impl StaleWord
{
    func opEquals(me, other: StaleWord)->bool => .path == other.path and .offset == other.offset and .state == other.state
}

impl ReleaseSummary
{
    // Returns whether both tell the same thing.
    mtd const isLike(other: *const ReleaseSummary)->bool
    {
        return .isNever == other.isNever and
               .isWild == other.isWild and
               .isFresh == other.isFresh and
               .hasPath == other.hasPath and
               (not .hasPath or .result == other.result and .after == other.after) and
               .releases.toSlice() == other.releases.toSlice() and
               .writes.toSlice() == other.writes.toSlice() and
               .held.toSlice() == other.held.toSlice() and
               .stale.toSlice() == other.stale.toSlice() and
               .exposed.toSlice() == other.exposed.toSlice()
    }
}

// Holds a use of a block after its release, or a release of what is no block.
struct ReleaseFinding
{
    id:       DiagnosticId
    position: u32     // Byte offset in the source, as in [[Compiler.IrInst]]
    released: u32     // Where the block was released, or `NoValue`
    slot:     u32     // Stack variable that was released, or `NoValue`
    levels:   Semantic.WarningLevels     // What the attributes do to each warning there
}

// Follows the blocks that a function releases, and finds the uses that come after on every path.
//
// The address of a block has a name, which stays the same wherever the address is kept. What another function,
// or a store in an unknown place, can have changed gets a new name, so that a block is never taken for another.
struct ReleaseAnalyzer
{
    findings: Array!{ReleaseFinding}     // Mistakes of the last function
    summary:  ReleaseSummary             // What it does for its callers
    asked:    Array!{AskedWrite}         // What the analysis asked of [[VariableUses]]

    private
    {
        module:    maybe *IrModule
        uses:      maybe *VariableUses
        function:  maybe *IrFunction
        marks:     maybe *const KeptMarks
        summaries: maybe *const Array!{ReleaseSummary}
        lost:      maybe *const Array!{bool}     // Functions that always leave with an error

        graph:     FlowGraph
        names:     Array!{ReleaseName}
        sameHash:  Array!{u32}            // Another name with the same hash plus one, or zero, for each name
        lastNamed: Array!{u32}            // Last name of each hash plus one, or zero, more of them than names
        fixed:     Array!{NamedValue}     // Value of each register that one instruction writes
        isMany:    Array!{bool}           // Whether several ones write it
        tested:    Array!{NullTest}       // What each condition says
        now:       ReleaseFacts
        rows:      Array!{ReleaseFacts}     // What is known at the start of each block
        leaving:   ReleaseFacts
        renewed:   Array!{u32}     // Names of a block that a path to it gives another value
        result:    NamedValue
        hasLeft:   bool
        isCut:     bool     // The rest of the block does not run, as far as is known
        isChanged: bool
        at:        u32
        position:  u32
        nextTouch: u64
        given:     Array!{NamedValue}
    }
}

// Asks whether a call to `function` can write a variable of the module.
struct AskedWrite
{
    function: u32     // As in [[VariableUses.isLeftBy]]
    offset:   u64
}

// Tells that a condition holds when a value is null, or when it is not.
private struct NullTest
{
    value:   NamedValue
    isEqual: bool
    isKnown: bool     // The condition always gives `isEqual`
}

impl ReleaseAnalyzer
{
    // Judges a function whose blocks are complete. Returns false when its paths are too intricate, and then
    // nothing is known of it. `uses` are those of the module.
    mtd analyze(module: *IrModule, function: *IrFunction, marks: *const KeptMarks, summaries: *const Array!{ReleaseSummary}, lost: *const Array!{bool}, uses: *VariableUses)->bool
        where .function keeps function
        where .lost keeps lost
        where .marks keeps marks
        where .module keeps module
        where .summaries keeps summaries
        where .uses keeps uses
    {
        const MaxVisits = 8
        .module    = module
        .uses      = uses
        .function  = function
        .marks     = marks
        .summaries = summaries
        .lost      = lost
        .asked.clear()
        .prepare()
        for MaxVisits
        {
            .isChanged = false
            .findings.clear()
            .visit()
            if not .isChanged
            {
                .summarize()
                return true
            }
        }

        .findings.clear()
        return false
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Paths

private impl ReleaseAnalyzer
{
    mtd prepare()
    {
        let function = unwrap .function
        .graph.buildOrder(function)
        .names.clear()
        .sameHash.clear()
        reset(ref .lastNamed, FirstHashes, 0_u32)
        for kind in [NameKind.Unknown, NameKind.Number, NameKind.Register, NameKind.Global]
        {
            discard .nameOf({kind: kind})
        }

        let values = function.values.count
        reset(ref .fixed, values, NamedValue{})
        reset(ref .isMany, values, false)
        reset(ref .tested, values, NullTest{})
        var defined: Array!{bool}
        defined.resize(values)
        for i in function.paramCount
        {
            defined[i] = true
            .fixed[i]  = {name: .nameOf({kind: .Parameter, index: i})}
        }

        for ref inst in function.code where writesValue(inst)
        {
            .isMany[inst.dst] = defined[inst.dst]
            defined[inst.dst] = true
        }

        .rows.resize(Math.max(.rows.count, function.blocks.count))
        for i in function.blocks.count
        {
            .rows[i].clear()
        }
    }

    // Returns the index of a name.
    mtd nameOf(wanted: ReleaseName)->u32
    {
        let hash = hashOf(wanted)
        var at   = .lastNamed[hash & (.lastNamed.count - 1)]
        while at != 0
        {
            let known = ref .names[at - 1]
            if known.kind == wanted.kind and
               known.parent == wanted.parent and
               known.index == wanted.index and
               known.offset == wanted.offset
            {
                return at - 1
            }

            at = .sameHash[at - 1]
        }

        if .names.count == .lastNamed.count
        {
            reset(ref .lastNamed, .names.count * 4, 0_u32)
            for name, i in .names
            {
                .link(cast(u32, i), hashOf(name))
            }
        }

        let index = cast(u32, .names.count)
        .names.add(wanted)
        .sameHash.add(0)
        .link(index, hash)
        return index
    }

    // Finds a name by its hash from now on.
    mtd link(index, hash: u32)
    {
        let last = ref .lastNamed[hash & (.lastNamed.count - 1)]
        .sameHash[index] = deref last
        deref last       = index + 1
    }

    mtd visit()
    {
        let function = unwrap .function
        .now.clear()
        .now.isSet = true
        for i in function.paramCount where .isMany[i]
        {
            .setWord(RegisterName, i, .fixed[i])
        }

        .hasLeft = false
        .leaving.clear()
        .result = {}
        .meet(0)
        for block in .graph.order
        {
            if not .rows[block].isSet
            {
                continue
            }

            .now.copyFrom(ref .rows[block])
            .isCut = false
            let range = function.blocks[block]
            for i in range.first until range.first + range.count
            {
                .at       = i
                .position = function.code[i].position
                .follow(ref function.code[i])
                if .isCut
                {
                    break
                }
            }

            if .isCut
            {
                continue
            }

            let last = function.terminatorOf(block)
            if last.op == .Return
            {
                .leave(last)
            }

            let next = successorsOf(last)
            let test = next.count == 2 ? .tested[last.dst] : NullTest{}
            for target, i in [next.first, next.second] where target != NoValue
            {
                if function.code[function.blocks[target].first].op == .Trap or test.isKnown and test.isEqual != (i == 0)
                {
                    continue
                }

                // The first block is for a condition that holds.
                let isNull = not test.isKnown and test.value.name != UnknownName and test.isEqual == (i == 0)
                if not isNull
                {
                    .meet(target)
                    continue
                }

                let count   = .now.released.count
                let known   = .now.stateOf(test.value.name)
                let isKnown = known != null
                let kept    = known != null ? deref known : ReleasedBlock{}
                .now.mark(test.value.name, .Null, 0)
                .meet(target)
                if isKnown
                {
                    .now.mark(kept.name, kept.state, kept.position, kept.isOwned)
                }
                else
                {
                    .now.released.resize(count)
                }
            }
        }
    }

    // Gives what is known to a block, which keeps what all its paths say.
    mtd meet(block: u32)
    {
        let row = ref .rows[block]
        if not row.isSet
        {
            row.copyFrom(ref .now)
            .isChanged = .isChanged or .graph.predecessorsOf(block).count > 1
            return
        }

        .isChanged = .join(row, ref .now, block) or .isChanged
    }

    // Keeps in `facts` what is also in `other`. Returns whether it says less than before.
    mtd join(facts, other: *ReleaseFacts, block: u32)->bool
    {
        var isLess = false
        var kept   = 0_u64
        var hint   = 0_u64
        .renewed.clear()
        .addStale(facts, other)
        for i in facts.words.count
        {
            // Paths that meet mostly hold the same words, in the same order.
            var word  = facts.words[i]
            let found = other.find(word.name, word.offset, hint)
            if found == other.words.count
            {
                let value = .staleOf(facts, other, word.value, .firstOf(other, word))
                isLess = isLess or value != word.value
                if value.name != UnknownName
                {
                    word.value        = value
                    facts.words[kept] = word
                    kept              += 1
                }

                continue
            }

            hint = found + 1
            if word.value == other.words[found].value
            {
                facts.words[kept] = word
                kept += 1
                continue
            }

            let stale = .staleOf(facts, other, word.value, other.words[found].value)
            if stale.name != UnknownName
            {
                isLess     = isLess or word.value != stale
                word.value = stale
            }
            else
            {
                let met = NamedValue{name: .nameOf({.Meet, word.name, block, word.offset})}
                isLess = isLess or word.value != met
                if other.words[found].value != met
                {
                    .renewed.add(met.name)
                }

                word.value = met
            }

            facts.words[kept] = word
            kept += 1
        }

        facts.words.resize(kept)
        kept = 0
        for i in facts.released.count
        {
            var item  = facts.released[i]
            let known = .isRenewed(item.name) ? null : other.stateOf(item.name)
            if known == null and item.state == .Null
            {
                isLess = true
                continue
            }

            let state = known == null or known.state == .Maybe ? ReleaseState.Maybe : item.state == .Null ? known.state : item.state
            isLess               = isLess or state != item.state
            item.position        = item.state == .Null and known != null ? known.position : item.position
            item.isOwned         = item.isOwned or known != null and known.isOwned
            item.state           = state
            facts.released[kept] = item
            kept                 += 1
        }

        facts.released.resize(kept)
        for ref item in other.released where item.state != .Null and facts.stateOf(item.name) == null
        {
            if .isRenewed(item.name)
            {
                continue
            }

            isLess = true
            facts.released.add(ReleasedBlock{item.name, .Maybe, item.position, item.isOwned})
        }

        let count = facts.writes.count
        let wild  = facts.isWild
        if other.isWild
        {
            facts.isWild = true
            facts.writes.clear()
        }

        for write in other.writes
        {
            facts.addWrite(write)
        }

        isLess = isLess or facts.isWild != wild or facts.writes.count != count
        return facts.exposed.addAll(ref other.exposed) or isLess
    }

    // Adds the words that only `other` holds, where the field that `facts` never wrote led to a block that both released.
    mtd addStale(facts, other: *ReleaseFacts)
    {
        if facts.released.isEmpty() or other.released.isEmpty()
        {
            return
        }

        for i in other.words.count
        {
            let word = other.words[i]
            if not word.value.isNull() and not word.value.canNull or facts.find(word.name, word.offset, i) != facts.words.count
            {
                continue
            }

            let first = .firstOf(facts, word)
            if .staleOf(facts, other, first, word.value).name != UnknownName
            {
                facts.words.add(NamedWord{word.name, word.offset, first})
            }
        }
    }

    // Returns what the function found in a word when it started, when `facts` never wrote it, and released what it leads to.
    mtd const firstOf(facts: *const ReleaseFacts, word: NamedWord)->NamedValue
    {
        if facts.released.isEmpty() or not .isFirstIn(facts, {name: word.name, offset: word.offset})
        {
            return {}
        }

        for ref item in facts.released
        {
            let name = ref .names[item.name]
            if name.kind == .Word and name.parent == word.name and name.offset == word.offset
            {
                return {name: item.name}
            }
        }

        return {}
    }

    // Returns the value that a field has on two paths which both released the block of one of them, when the other one is
    // the same or null, or an unknown value.
    mtd const staleOf(facts, other: *const ReleaseFacts, a, b: NamedValue)->NamedValue
    {
        if facts.released.isEmpty() or other.released.isEmpty()
        {
            return {}
        }

        if a.name == UnknownName or b.name == UnknownName or a.isLoose or b.isLoose
        {
            return {}
        }

        var result = a.isNull() ? b : a
        if result.name == NumberName or result.offset != 0 or not a.isNull() and not b.isNull() and a.name != b.name
        {
            return {}
        }

        for known in [facts.stateOf(result.name), other.stateOf(result.name)]
        {
            if known == null or known.state != .Released
            {
                return {}
            }
        }

        result.canNull = a.isNull() or b.isNull() or a.canNull or b.canNull
        return result
    }

    // Returns whether a path brings another value for a name that the last turn of a loop gave to the one before.
    mtd const isRenewed(name: u32)->bool
    {
        for met in .renewed where .comesFrom(name, met)
        {
            return true
        }

        return false
    }

    mtd leave(inst: *const IrInst)
    {
        let value = inst.type == .Void ? NamedValue{} : .valueOf(inst.a)
        if inst.type == .I64 and (unwrap .marks).returnsAddress
        {
            .judgeUse(value, .SanityErrReturnReleased)
        }

        if not .hasLeft
        {
            .leaving.copyFrom(ref .now)
            .hasLeft = true
            .result  = value
            return
        }

        .result = .result == value ? value : {}
        discard .join(ref .leaving, ref .now, NoValue)
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Values and memory

private impl ReleaseAnalyzer
{
    mtd const kindOf(name: u32)->NameKind => .names[name].kind

    mtd const valueOf(value: IrValue)->NamedValue
    {
        if value == NoValue
        {
            return {}
        }

        if not .isMany[value]
        {
            return .fixed[value]
        }

        let index = .now.find(RegisterName, value)
        return index == .now.words.count ? {} : .now.words[index].value
    }

    mtd setWord(name: u32, offset: u64, value: NamedValue)
    {
        let index = .now.find(name, offset)
        if index != .now.words.count
        {
            .now.words[index].value = value
        }
        else
        {
            .now.words.add(NamedWord{name, offset, value})
        }
    }

    mtd setValue(value: IrValue, given: NamedValue)
    {
        if value == NoValue
        {
            return
        }

        if .isMany[value]
        {
            .setWord(RegisterName, value, given)
        }
        else
        {
            .fixed[value] = given
        }
    }

    // Returns the name of what the current instruction makes, which is no longer what it made before.
    mtd make(kind = NameKind.Made, part = 0_u64)->NamedValue
    {
        let count = .names.count
        let name  = .nameOf({kind, 0, .at, part})
        if .names.count != count
        {
            // Nothing refers to a new name.
            return {name: name}
        }

        var kept = 0_u64
        for i in .now.words.count
        {
            let word = .now.words[i]
            if .comesFrom(word.name, name)
            {
                continue
            }

            .now.words[kept] = word
            if .comesFrom(word.value.name, name)
            {
                .now.words[kept].value = {}
            }

            kept += 1
        }

        .now.words.resize(kept)
        kept = 0
        for i in .now.released.count where not .comesFrom(.now.released[i].name, name)
        {
            let item = .now.released[i]
            .now.released[kept] = item
            kept += 1
        }

        .now.released.resize(kept)
        return {name: name}
    }

    // Returns whether a name was read from another one.
    mtd const comesFrom(name, origin: u32)->bool
    {
        var item = name
        while true
        {
            if item == origin
            {
                return true
            }

            if .names[item].kind != .Word
            {
                return false
            }

            item = .names[item].parent
        }

        return false
    }

    // Returns whether the bytes after two different names can be the same ones.
    mtd const canMeet(first, second: u32)->bool
    {
        let a = .names[first]
        let b = .names[second]
        if a.kind == .Register or b.kind == .Register
        {
            return false
        }

        if a.kind == .Slot or b.kind == .Slot
        {
            let isLocal = (a.kind == .Slot or a.kind == .Global) and (b.kind == .Slot or b.kind == .Global)
            return not isLocal and .now.exposed.hasSlot(a.kind == .Slot ? a.index : b.index)
        }

        return true
    }

    // Forgets the words that a write of `size` bytes, or of any number when it is zero, can change.
    mtd forget(place: NamedValue, size: u64)
    {
        var kept = 0_u64
        for i in .now.words.count
        {
            let word  = .now.words[i]
            let isMet = word.name == place.name
                        ? place.isLoose or size == 0 or word.offset + #wrap 8 > place.offset and word.offset < place.offset + #wrap size
                        : .canMeet(word.name, place.name)
            if not isMet
            {
                .now.words[kept] = word
                kept += 1
            }
        }

        .now.words.resize(kept)
        if .kindOf(place.name) != .Slot
        {
            .now.addWrite({place.name, place.offset, place.isLoose ? 0_u64 : size})
        }
        else if .now.exposed.hasSlot(.names[place.name].index)
        {
            .now.addWrite({place.name, place.offset, 0})
        }
    }

    // Returns the variables of the module that lead to a released block, and that a call to `function` leaves as they are.
    // `NoValue` is for a function that is not known.
    mtd wordsLeftBy(function: u32)->Array!{NamedWord}
    {
        var kept: Array!{NamedWord}
        for ref word in .now.words where word.name == GlobalName and not word.value.isLoose
        {
            let known = word.value.name < NumberName + 1 ? null : .now.stateOf(word.value.name)
            if known == null or known.state != .Released
            {
                continue
            }

            .asked.add({function, word.offset})
            if (unwrap .uses).isLeftBy(unwrap .module, function, word.offset)
            {
                kept.add(word)
            }
        }

        return kept
    }

    // Forgets what a function that nothing tells about can change, `NoValue` being for one that is not known.
    mtd forgetAll(function: u32)
    {
        // A variable of the module that still leads to a released block matters to what comes next.
        let kept = .wordsLeftBy(function)
        .forget({}, 0)
        .now.isWild = true
        .now.writes.clear()
        for ref word in kept
        {
            .setWord(word.name, word.offset, word.value)
        }
    }

    // Returns whether the 8 bytes at a place are those that the function found there.
    mtd const isFirst(place: NamedValue)->bool => .isFirstIn(ref .now, place)

    mtd const isFirstIn(facts: *const ReleaseFacts, place: NamedValue)->bool
    {
        let kind = .kindOf(place.name)
        if facts.isWild or place.isLoose or kind != .Global and kind != .Parameter and kind != .Word
        {
            return false
        }

        for ref write in facts.writes
        {
            if write.name != place.name
               ? .canMeet(write.name, place.name)
               : write.size == 0 or write.offset + #wrap write.size > place.offset and write.offset < place.offset + #wrap 8
            {
                return false
            }
        }

        return true
    }

    // Returns the word at a place, and gives it a name when it has none. `part` tells two of them apart that one
    // instruction reads.
    mtd wordAt(place: NamedValue, part = 0_u64)->NamedValue
    {
        if place.name != UnknownName and not place.isLoose
        {
            let index = .now.find(place.name, place.offset)
            if index != .now.words.count
            {
                return .now.words[index].value
            }
        }

        let isFirst = .isFirst(place)
        let value   = isFirst ? NamedValue{name: .nameOf({.Word, place.name, 0, place.offset})} : .make(.Made, part)
        if place.name != UnknownName and not place.isLoose
        {
            .setWord(place.name, place.offset, value)
        }

        return value
    }

    // Tells that a value goes where something else can find it.
    mtd expose(value: NamedValue)
    {
        let name = .names[value.name]
        if name.kind == .Slot
        {
            .now.exposed.addSlot(name.index)
        }
        else if name.kind == .Parameter
        {
            .now.exposed.addParam(name.index)
        }
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Instructions

private impl ReleaseAnalyzer
{
    mtd report(id: DiagnosticId, released: u32, slot = NoValue)
    {
        let range = (unwrap .marks).checksAt(.at)
        if range.checks & .Lifecycle
        {
            .findings.add(ReleaseFinding{id, .position, released, slot, range.levels})
        }
    }

    // Judges a use of the bytes at an address.
    mtd judgeUse(address: NamedValue, id = DiagnosticId.SanityErrUseAfterFree)
    {
        let known = address.name == UnknownName ? null : .now.stateOf(address.name)
        if known == null or known.isOwned or known.state == .Null
        {
            return
        }

        if known.state == .Released
        {
            .report(id, known.position)
        }
        else if id == .SanityErrUseAfterFree
        {
            .report(.SanityWarnPossibleUseAfterFree, NoValue)
        }
    }

    // Judges the release of a block, then keeps it in mind. `isEnd` tells that a value releases it at its end.
    //
    // With `isApart`, a function took the block from a variable of the module: its caller gives nothing, and cannot
    // tell that this path is meant to run.
    mtd release(value: NamedValue, isEnd: bool, isOwned = false, isApart = false)
    {
        if value.name == UnknownName or value.name == NumberName or value.isLoose
        {
            return
        }

        let name  = .names[value.name]
        let known = .now.stateOf(value.name)
        if value.canNull
        {
            // It is only released again on the paths where it is null, for nothing.
            return
        }

        if isEnd
        {
            // The end of a value only releases what is still there.
        }
        else if name.kind == .Slot
        {
            .report(.SanityErrFreeBorrowed, NoValue, name.index)
            return
        }
        else if name.kind == .Global
        {
            .report(.SanityErrFreeGlobal, NoValue)
            return
        }
        else if known != null and known.state == .Released and not isApart
        {
            .report(.SanityErrDoubleFree, known.position)
        }

        if value.offset == 0 and name.kind != .Slot and name.kind != .Global
        {
            .now.mark(value.name, .Released, .position, isOwned)
        }
    }

    mtd store(place: NamedValue, size: u64, value: NamedValue)
    {
        .expose(value)
        .forget(place, size)
        if size == 8 and place.name != UnknownName and not place.isLoose
        {
            .setWord(place.name, place.offset, value)
        }
    }

    mtd copy(target, source: NamedValue, size: u64)
    {
        // The words of a larger value have no name.
        const MaxCopied = 256_u64
        var words: Array!{NamedValue}
        if size <= MaxCopied
        {
            for i in size / 8
            {
                words.add(.wordAt(source.after(i * 8), i))
            }
        }

        .forget(target, size)
        for word, i in words
        {
            .expose(word)
            if target.name != UnknownName and not target.isLoose
            {
                .setWord(target.name, target.offset + i * 8, word)
            }
        }
    }

    mtd follow(inst: *const IrInst)
    {
        switch inst.op
        {
        case .Const:
            .setValue(inst.dst, {name: NumberName, offset: inst.imm})

        case .Copy:
            if inst.dst != inst.a
            {
                .setValue(inst.dst, .valueOf(inst.a))
                .tested[inst.dst] = .tested[inst.a]
            }

        case .Add, .Sub:
            .setValue(inst.dst, .sumOf(.valueOf(inst.a), .valueOf(inst.b), inst.op == .Sub))

        case .Eq, .Ne:
            let a = .valueOf(inst.a)
            let b = .valueOf(inst.b)
            .setValue(inst.dst, {})
            .tested[inst.dst] = {}
            if b.isNull() and .kindOf(a.name) == .Failed
            {
                .tested[inst.dst] = {{}, inst.op == .Ne, true}
            }
            else if b.isNull() and
                    a.name != UnknownName and
                    a.offset == 0 and
                    not a.isLoose and
                    not a.canNull
            {
                .tested[inst.dst] = {a, inst.op == .Eq}
            }
            else if b.isNull() and .tested[inst.a].isKnown
            {
                .tested[inst.dst] = {{}, .tested[inst.a].isEqual != (inst.op == .Eq), true}
            }
            else if b.isNull() and .tested[inst.a].value.name != UnknownName
            {
                // The condition is compared with false.
                .tested[inst.dst] = {.tested[inst.a].value, .tested[inst.a].isEqual != (inst.op == .Eq)}
            }

        case .Select:
            let a = .valueOf(inst.a)
            .setValue(inst.dst, a == .valueOf(inst.b) ? a : {})

        case .SlotAddress:
            .setValue(inst.dst, {name: .nameOf({kind: .Slot, index: inst.a}), offset: inst.imm})

        case .GlobalAddress:
            .setValue(inst.dst, {name: GlobalName, offset: inst.imm})

        case .Load:
            let place = .valueOf(inst.a).after(inst.imm)
            .judgeUse(place)
            let value = inst.type == .I64 ? .wordAt(place) : NamedValue{}
            for ref item in .now.released where item.name == value.name and value.name != UnknownName
            {
                // The owner still shows the block that it released, so this is no view from before.
                item.isOwned = false
            }

            .setValue(inst.dst, value)

        case .Store:
            let place = .valueOf(inst.a).after(inst.imm)
            .judgeUse(place)
            .store(place, sizeOf(inst.type), inst.type == .I64 ? .valueOf(inst.b) : {})

        case .MemZero:
            let place = .valueOf(inst.a)
            .judgeUse(place)
            .forget(place, inst.imm)
            for i in Math.min(inst.imm / 8, 32) where place.name != UnknownName and not place.isLoose
            {
                .setWord(place.name, place.offset + i * 8, {name: NumberName})
            }

        case .MemCopy:
            let target = .valueOf(inst.a)
            let source = .valueOf(inst.b)
            .judgeUse(source)
            .judgeUse(target)
            .copy(target, source, inst.imm)

        case .MemEqual:
            .judgeUse(.valueOf(inst.a))
            .judgeUse(.valueOf(inst.b))
            .setValue(inst.dst, {})

        case .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd,
             .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
            let place = .valueOf(inst.a)
            .judgeUse(place)
            if inst.op != .AtomicLoad
            {
                .expose(.valueOf(inst.b))
                .forget(place, 8)
            }

            .setValue(inst.dst, {})

        case .Vector:
            .forget({name: .valueOf(inst.a).name, isLoose: true}, 0)

        case .Call, .CallIndirect, .CallHost:
            .call(inst)

        default:
            if writesValue(inst)
            {
                .setValue(inst.dst, {})
            }
        }
    }

    mtd const sumOf(a, b: NamedValue, isLess: bool)->NamedValue
    {
        if b.name == NumberName and not b.isLoose
        {
            return a.name == UnknownName ? {} : a.after(isLess ? 0 - #wrap b.offset : b.offset)
        }

        if isLess
        {
            return a.name == UnknownName or a.name == NumberName ? {} : {name: a.name, isLoose: true}
        }

        if a.name == NumberName and not a.isLoose
        {
            return b.name == UnknownName ? {} : b.after(a.offset)
        }

        // An index has no name, or one that nothing releases.
        for item in [a, b]
        {
            let kind = .kindOf(item.name)
            if kind == .Slot or kind == .Global or item.name != UnknownName and .now.stateOf(item.name) != null
            {
                return {name: item.name, isLoose: true}
            }
        }

        return {}
    }

    mtd call(inst: *const IrInst)
    {
        let marks = unwrap .marks
        .given.clear()
        for i in inst.imm
        {
            .given.add(.valueOf((unwrap .function).arguments[inst.b + i]))
        }

        let request = marks.requestAt(.at)
        if request != null
        {
            // The request comes after the object, last.
            let place = .given.isEmpty() ? NamedValue{} : .given.back().after(request.offset)
            switch request.kind
            {
            case .Release:
                .judgeUse(place)
                .release(.wordAt(place), false)

            case .Make:
                .store(place, 8, .make(.Fresh))

            case .None:
                break
            }

            .setValue(inst.dst, {})
            return
        }

        let all   = unwrap .summaries
        let place = inst.op == .CallHost ? (unwrap .lost).count + inst.a : cast(u64, inst.a)
        let known = inst.op != .CallIndirect and all[place].isKnown ? ref all[place] : null
        if known != null and known.isNever
        {
            .isCut = true
            return
        }

        if known == null
        {
            for value in .given
            {
                .expose(value)
            }

            .forgetAll(inst.op == .Call ? inst.a : NoValue)
            .setValue(inst.dst, inst.dst != NoValue and inst.type == .I64 ? .make() : {})
            .failAfter(inst)
            return
        }

        // Everything is read before anything is written.
        let isEnd = marks.isEnd(.at)
        var released: Array!{NamedValue}
        for ref path, i in known.releases
        {
            released.add(.follow(path, i + 1))
        }

        var places: Array!{NamedValue}
        for ref write, i in known.writes
        {
            places.add(.follow(ref write.path, known.releases.count + i + 1))
        }

        let result = known.hasPath ? .follow(ref known.result, known.releases.count + known.writes.count + 1) : NamedValue{}
        var held: Array!{NamedValue}
        for ref word, i in known.held
        {
            held.add(.follow(ref word.path, known.releases.count + known.writes.count + i + 2).after(word.after))
        }

        var stale: Array!{NamedWord}
        for ref word, i in known.stale
        {
            let part  = known.releases.count + known.writes.count + known.held.count + 2 * i + 2
            let after = .follow(ref word.path, part)
            let place = after.after(word.offset)
            var value = word.state == .Null ? {name: NumberName} : .wordAt(place, (part + 1) * MaxSteps)
            value.canNull = word.state == .Maybe and not value.isNull()
            if place.name != UnknownName and not place.isLoose
            {
                stale.add(NamedWord{place.name, place.offset, value})
            }
        }

        for param in known.exposed where param < .given.count
        {
            .expose(.given[param])
        }

        // What it receives, or writes at a place that is not known, can seem to be a variable that it never writes.
        let function = inst.op == .Call ? inst.a : NoValue
        let kept     = known.isWild or not known.writes.isEmpty() ? .wordsLeftBy(function) : Array!{NamedWord}{}
        if known.isWild
        {
            for value in .given
            {
                .forget({name: value.name, isLoose: true}, 0)
            }

            .forgetAll(function)
        }

        for ref write, i in known.writes
        {
            .forget(write.size == 0 ? {name: places[i].name, isLoose: true} : places[i].after(write.offset), write.size)
        }

        for ref word in kept
        {
            .setWord(word.name, word.offset, word.value)
        }

        for value, i in released
        {
            .release(value, isEnd, known.releases[i].isOwned, known.releases[i].param == NoValue)
        }

        for ref word in stale
        {
            let state = .now.stateOf(word.value.name)
            if not word.value.canNull or state != null and state.state == .Released
            {
                .setWord(word.name, word.offset, word.value)
            }
        }

        if known.hasPath and inst.type == .I64
        {
            .setValue(inst.dst, result.after(known.after))
        }
        else
        {
            let made = inst.dst != NoValue and inst.type == .I64 ? .make(known.isFresh ? .Fresh : .Made) : NamedValue{}
            .setValue(inst.dst, made)
            for value, i in held where made.name != UnknownName
            {
                .setWord(made.name, known.held[i].offset, value)
            }
        }

        .failAfter(inst)
    }

    // Writes that there is an error, after a call that always fails.
    mtd failAfter(inst: *const IrInst)
    {
        if inst.op == .Call and (unwrap .lost)[inst.a] and not .given.isEmpty()
        {
            .store(.given.back(), 8, .make(.Failed))
        }
    }

    // Returns the value that a path of the function that is called leads to.
    mtd follow(path: *const ReleasePath, part: u64)->NamedValue
    {
        var value = path.param == NoValue ? {name: GlobalName} : path.param < .given.count ? .given[path.param] : NamedValue{}
        for i in path.count
        {
            value = .wordAt(value.after(path.offsets[i]), part * MaxSteps + i)
        }

        return value
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Summary

private impl ReleaseAnalyzer
{
    // Writes how a caller finds a name. Returns false when it cannot.
    mtd const describe(name: u32, path: *ReleasePath)->bool
    {
        let item = .names[name]
        switch item.kind
        {
        case .Global:
            deref path = {param: NoValue}
            return true

        case .Parameter:
            deref path = {param: item.index}
            return true

        case .Word:
            if not .describe(item.parent, path) or path.count == MaxSteps
            {
                return false
            }

            path.offsets[path.count] = item.offset
            path.count += 1
            return true

        default:
            return false
        }
    }

    mtd summarize()
    {
        .summary = {isKnown: true, isNever: not .hasLeft}
        if not .hasLeft
        {
            return
        }

        var path: ReleasePath
        if .result.name != UnknownName and
           .result.name != NumberName and
           not .result.isLoose and
           .describe(.result.name, ref path)
        {
            .summary.hasPath = true
            .summary.result  = path
            .summary.after   = .result.offset
        }

        for ref item in .leaving.released where item.state == .Released and .describe(item.name, ref path)
        {
            .summary.releases.add(path)
        }

        .summary.isWild = .leaving.isWild
        for ref write in .leaving.writes where .kindOf(write.name) != .Fresh
        {
            if .describe(write.name, ref path)
            {
                .summary.writes.add(PathWrite{path, write.offset, write.size})
            }
            else
            {
                .summary.isWild = true
            }
        }

        .findStale()
        for i in (unwrap .function).paramCount where .leaving.exposed.hasParam(i)
        {
            .summary.exposed.add(i)
        }

        .summary.isFresh = .result.name != UnknownName and .kindOf(.result.name) == .Fresh
        if not .summary.isFresh or .result.offset != 0 or .result.isLoose
        {
            return
        }

        for ref word in .leaving.words where word.name == .result.name and not word.value.isLoose
        {
            if .kindOf(word.value.name) == .Parameter and .describe(word.value.name, ref path)
            {
                .summary.held.add(HeldWord{word.offset, path, word.value.offset})
            }
        }
    }

    // Finds the fields that the function wrote and that can still lead to a block that it released.
    mtd findStale()
    {
        for ref item in .leaving.released where item.state == .Released and .kindOf(item.name) == .Word
        {
            let first = .names[item.name]
            let index = .leaving.find(first.parent, first.offset)
            var path: ReleasePath
            if index == .leaving.words.count or
               .isFirstIn(ref .leaving, {name: first.parent, offset: first.offset}) or
               not .describe(first.parent, ref path)
            {
                continue
            }

            let value = .leaving.words[index].value
            if value.isNull()
            {
                .summary.stale.add(StaleWord{path, first.offset, .Null})
            }
            else if value.name == item.name and value.offset == 0 and not value.isLoose
            {
                .summary.stale.add(StaleWord{path, first.offset, value.canNull ? .Maybe : .Same})
            }
        }
    }
}
