#global private
// A result returned by value has no name. It is released when the statement that built it
// ends, and so is every field, array element and buffer reached through it.
using Swag

struct TempPart
{
    bytes: [8] u8
    owned: maybe [*] u8
    size:  u64
}

impl TempPart
{
    mtd opDrop()
    {
        .size = 0
    }

    #[Swag.NoInline]
    mtd const view()->[..] const u8
    {
        return cast([..] const u8, .bytes)
    }

    #[Swag.Inline]
    mtd const viewInline()->[..] const u8
    {
        return cast([..] const u8, .bytes)
    }

    #[Swag.Inline]
    mtd const ownedInline()->maybe [*] const u8 => .owned

    #[Swag.Inline]
    mtd const viewThroughLocal()->[..] const u8
    {
        let bytes = .viewInline()
        return bytes
    }

    #[Swag.NoInline]
    mtd const viewIfAny()->maybe [..] const u8
    {
        return .size ? cast([..] const u8, .bytes) : null
    }

    #[Swag.NoInline]
    mtd const count()->u64 => .size

    #[Swag.Inline]
    mtd const countInline()->u64
    {
        let bytes = .viewInline()
        return bytes.count
    }

    #[Swag.Implicit, Swag.Inline]
    mtd const opCast()->string
    {
        return Swag.makeString(ref .bytes[0], .size)
    }
}

interface ITempSize
{
    mtd const weight()->u64
}

impl ITempSize for TempPart
{
    mtd const impl weight()->u64 => .size
}

struct TempWhole
{
    part:  TempPart
    other: maybe *s32
    name:  string = "whole"
}

// A view with methods of its own, as the reversed or paired traversals return.
struct TempSpan
{
    late bytes: [..] const u8
}

impl TempSpan
{
    #[Swag.Inline]
    mtd const first()->*const u8 => ref .bytes[0]

    #[Swag.NoInline]
    mtd const firstCalled()->*const u8 => ref .bytes[0]
}

struct TempBag
{
    spans: [2] TempSpan
    count: u64
}

impl TempBag
{
    #[Swag.NoInline]
    mtd add(value: #move TempSpan)
    {
        .spans[.count] = #move value
        .count         += 1
    }
}

// Traversed through '#[Macro] opVisit', like the standard collections.
struct TempList
{
    parts: [2] TempPart
}

impl TempList
{
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        for visitIdx in 2_u64
        {
            #inject(stmt, item = cast(*const TempPart, ref .parts[visitIdx]), index = visitIdx)
        }
    }
}

// Holds elements that carry views of their own.
struct TempRow
{
    names: [2] TempLabel
    live:  bool
}

struct TempLabel
{
    text: string
    size: s64
}

impl TempRow
{
    mtd opDrop() { .live = false }

    #[Swag.Inline]
    mtd const opIndexPtr(index: u64)->*const TempLabel => ref .names[index]

    #[Swag.NoInline]
    mtd const last()->*const TempLabel => ref .names[1]
}

#[Swag.NoInline]
func makeRow()->TempRow => {names: [{"one", 1}, {"three", 3}], live: true}

struct TempPlain
{
    x, y: s32
}

#[Swag.NoInline]
func makePart()->TempPart
{
    var result: TempPart
    result.size = 2
    return result
}

#[Swag.NoInline]
func makeWhole()->TempWhole
{
    var result: TempWhole
    result.part.size = 3
    return result
}

#[Swag.NoInline]
func makeList()->TempList
{
    var result: TempList
    result.parts[0].size = 2
    result.parts[1].size = 5
    return result
}

#[Swag.NoInline]
func tryMakePart(ready: bool)->TempPart fail
{
    if not ready
    {
        fail "not ready"
    }

    return makePart()
}

#[Swag.Inline]
func makeWholeInline()->TempWhole
{
    var result: TempWhole
    return result
}

#[Swag.NoInline]
func forwardView(view: [..] const u8)->[..] const u8
{
    return view
}

#[Swag.NoInline]
func span(bytes: [..] const u8)->TempSpan
{
    return {bytes}
}

// ---------------------------------------------------------------------------
// Faults: the view is read after the statement that built its storage.
// ---------------------------------------------------------------------------

func bindFieldAddress()->u64
{
    // swc-expected-note@+ {{sema_note_borrow_temporary_here}}
    let part = ref makeWhole().part     // swc-expected-error {{sanity_err_borrow_temporary}}
    return part.size
}

func bindFieldAddressInlineMaker()->u64
{
    let part = ref makeWholeInline().part     // swc-expected-error {{sanity_err_borrow_temporary}}
    return part.size
}

func bindElementAddress()->u8
{
    let byte = ref makeWhole().part.bytes[1]     // swc-expected-error {{sanity_err_borrow_temporary}}
    return deref byte
}

func returnFieldAddress()->*u64
{
    return ref makePart().size     // swc-expected-error {{sanity_err_borrow_temporary}}
}

func bindFieldSlice()->u64
{
    let bytes: [..] const u8 = makePart().bytes     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindOwnedBuffer()->u8
{
    let owned = makePart().owned     // swc-expected-error {{sanity_err_borrow_temporary}}
    return owned![0]
}

func bindMethodView()->u64
{
    // swc-expected-note@+ {{sema_note_borrow_temporary_here}}
    let bytes = makePart().view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindMethodViewOfField()->u64
{
    let bytes = makeWhole().part.view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func returnMethodView()->[..] const u8
{
    return makePart().view()     // swc-expected-error {{sanity_err_borrow_temporary}}
}

func assignMethodView()->u64
{
    var bytes: [..] const u8 = "ab"
    bytes = makePart().view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindForwardedView()->u64
{
    let bytes = forwardView(makePart().view())     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

// An expanded accessor gives the same verdict as a called one.
func bindInlineView()->u64
{
    let bytes = makePart().viewInline()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindInlineViewOfField()->u64
{
    let bytes = makeWhole().part.viewInline()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindInlineViewThroughLocal()->u64
{
    let bytes = makePart().viewThroughLocal()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func returnInlineView()->[..] const u8
{
    return makePart().viewInline()     // swc-expected-error {{sanity_err_borrow_temporary}}
}

func bindConvertedField()->u64
{
    let text: string = makeWhole().part     // swc-expected-error {{sanity_err_borrow_temporary}}
    return text.count
}

func bindInlineOwnedBuffer()->u8
{
    let owned = makePart().ownedInline()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return owned![0]
}

func bindViewOfView()->u8
{
    let first = span(makePart().bytes).first()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return deref first
}

func bindViewOfViewCalled()->u8
{
    let first = span(makePart().bytes).firstCalled()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return deref first
}

// The loop ends the list it iterates.
func keepElementOfTemporaryList()->u64
{
    var last: [..] const u8 = "ab"
    for part in makeList()
    {
        last = part.view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    }

    return last.count
}

func keepElementOfTemporaryListInline()->u64
{
    var last: [..] const u8 = "ab"
    for part in makeList()
    {
        last = part.viewInline()     // swc-expected-error {{sanity_err_borrow_temporary}}
    }

    return last.count
}

func returnElementOfTemporaryList()->[..] const u8
{
    for part in makeList()
    {
        return part.viewInline()     // swc-expected-error {{sanity_err_borrow_temporary}}
    }

    return ""
}

// Every outcome of an expression is judged, whichever one names longer-lived storage.
func bindConditionalView(flag: bool, other: [..] const u8)->u64
{
    let bytes = flag ? other : makePart().view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindConditionalInlineView(flag: bool, other: [..] const u8)->u64
{
    let bytes = flag ? makePart().viewInline() : other     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func returnConditionalView(flag: bool, other: [..] const u8)->[..] const u8
{
    return flag ? other : makePart().view()     // swc-expected-error {{sanity_err_borrow_temporary}}
}

func bindFallbackView(other: [..] const u8)->u64
{
    let bytes = makePart().viewIfAny() orelse other     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func assignFallbackView(other: maybe [..] const u8)->u64
{
    var bytes: [..] const u8 = "ab"
    bytes = other orelse makePart().view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindCheckedView()->u64
{
    let bytes = (expect tryMakePart(true)).view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindCaughtView(other: [..] const u8)->u64
{
    let bytes = catch (try tryMakePart(true)).view() orelse other     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindViewInRecord()->u64
{
    let record = {view: (expect tryMakePart(true)).viewInline()}     // swc-expected-error {{sanity_err_borrow_temporary}}
    return record.view.count
}

func bindViewInArray()->u64
{
    let list = [(expect tryMakePart(true)).viewInline()]     // swc-expected-error {{sanity_err_borrow_temporary}}
    return list[0].count
}

// A box points at its value: it cannot keep a view of a temporary, nor an owner that drops.
func boxView()->bool
{
    let boxed: const any = makePart().view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return boxed is [..] const u8
}

func boxInlineView()->bool
{
    let boxed: const any = makePart().viewInline()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return boxed is [..] const u8
}

func boxOwner()->bool
{
    let boxed: const any = makePart()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return boxed is TempPart
}

func bindInterfaceOfOwner()->u64
{
    let sized: ITempSize = makePart()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return sized.weight()
}

func bindIndexedElementAddress()->s64
{
    let label = ref makeRow()[1]     // swc-expected-error {{sanity_err_borrow_temporary}}
    return label.size
}

func bindReturnedElementAddress()->s64
{
    let label = makeRow().last()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return label.size
}

func returnThroughSpan()->*const u8
{
    var bytes: [4] u8
    return span(bytes).first()     // swc-expected-error {{sanity_err_borrow_escape}}
}

// ---------------------------------------------------------------------------
// Sound: the view ends with its statement, or never reached the temporary.
// ---------------------------------------------------------------------------

func readFieldInStatement()->u64
{
    let size  = makeWhole().part.size
    let count = makePart().view().count + makePart().viewInline().count
    return size + count + makePart().count() + makePart().countInline()
}

func passViewInStatement()->u64
{
    return forwardView(makeWhole().part.view()).count
}

// A pointer or string read out of a result by value leads to other storage.
func copyCarrierField()->string
{
    let other = makeWhole().other
    discard other
    return makeWhole().name
}

func copyPlainField()->s32
{
    func makePlain()->TempPlain => {1, 2}

    let x     = makePlain().x
    let whole = makePlain()
    let y     = ref whole.y
    return x + deref y
}

func nameTheOwner()->u64
{
    let owner = makeWhole()
    let part  = ref owner.part
    let bytes = owner.part.view()
    return part.size + bytes.count
}

func iterateFieldOfTemporary()->u32
{
    var total: u32
    for byte in makeWhole().part.bytes
    {
        let copy = byte
        total += copy
    }

    return total
}

func iterateViewOfTemporary()->u32
{
    var total: u32
    for byte in makePart().view()
    {
        let copy = byte
        total += copy
    }

    return total
}

func iterateTemporaryList()->u64
{
    var total: u64
    for part, index in makeList()
    {
        let bytes          = part.view()
        let inside         = part.viewInline()
        let whole          = ref part.bytes
        var spans: TempBag = {}
        spans.add(span(bytes))
        total += bytes.count + inside.count + part.size + index
        total += (deref whole)[0] + spans.spans[0].bytes.count
    }

    return total
}

// The span is a temporary, but what it views is named and lives on.
func viewThroughTemporarySpan()->u8
{
    let owner = makeWhole()
    let first = span(owner.part.bytes).first()
    let again = span(owner.part.bytes).firstCalled()
    let bytes = span(owner.part.bytes).bytes
    return deref first + deref again + bytes[0]
}

// A copied element leaves the storage behind, even when it carries views of its own.
func copyElement()->u64
{
    let indexed  = makeRow()[0]
    let loaded   = deref makeRow().last()
    let selected = makeRow().names[1]
    let text     = makeRow().last().text
    var assigned: TempLabel
    assigned = makeRow()[0]
    return indexed.text.count + loaded.text.count + selected.text.count + text.count + assigned.text.count
}

func readOutcomesInStatement(flag: bool, other: [..] const u8)->u64
{
    let left  = (flag ? makePart().view() : other).count
    let right = (makePart().viewIfAny() orelse other).count
    let owner = expect tryMakePart(true)
    let bytes = flag ? owner.view() : other
    return left + right + bytes.count + (expect tryMakePart(true)).view().count
}

// The box of a plain result keeps it in the frame.
func boxPlain()->s32
{
    func makePlain()->TempPlain => {4, 2}

    let boxed: const any = makePlain()
    return (expect cast(TempPlain, boxed)).x
}

func passOwnerAsInterface()->u64
{
    func read(sized: ITempSize)->u64 => sized.weight()

    return read(makePart())
}

// The operand of 'try' or 'expect' is the whole chain, so the temporary sits inside it.
func bindViewUnderTry(ready: bool)->u64 fail
{
    // swc-expected-note@+ {{sema_note_borrow_temporary_here}}
    let bytes = try tryMakePart(ready).view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func bindViewUnderExpect(ready: bool)->u64
{
    // swc-expected-note@+ {{sema_note_borrow_temporary_here}}
    let bytes = expect tryMakePart(ready).view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

struct TempReader
{
    total: u64
    kept:  TempPart
}

impl TempReader
{
    // The view reads the result of the call, not the receiver of this method.
    mtd readExpanded(source: *const TempWhole)->u64
    {
        // swc-expected-note@+ {{sema_note_borrow_temporary_here}}
        let owned = copyPart(source).ownedInline()     // swc-expected-error {{sanity_err_borrow_temporary}}
        return owned ? .total : 0
    }

    mtd const keptBytes()->maybe [*] const u8 => .kept.ownedInline()
}

#[Swag.NoInline]
func copyPart(source: *const TempWhole)->TempPart => TempPart{source.part.bytes, source.part.owned, source.part.size}

#[Swag.NoInline]
func afterFirst(text: string)->string => text[1 to]

#[Swag.NoInline]
func afterFirstIfAny(text: string)->maybe string => text.count ? text[1 to] : null

// A part of a string views the same bytes as the string.
func bindPartOfText()->u64
{
    // swc-expected-note@+ {{sema_note_borrow_temporary_here}}
    let part = afterFirst(makePart())     // swc-expected-error {{sanity_err_borrow_temporary}}
    return part.count
}

func bindUnwrappedPartOfText()->u64
{
    // swc-expected-note@+ {{sema_note_borrow_temporary_here}}
    let part = unwrap afterFirstIfAny(makePart())     // swc-expected-error {{sanity_err_borrow_temporary}}
    return part.count
}

func bindSliceOfView()->u64
{
    // swc-expected-note@+ {{sema_note_borrow_temporary_here}}
    let bytes = makePart().view()[1 to]     // swc-expected-error {{sanity_err_borrow_temporary}}
    return bytes.count
}

func copyElementOfView()->u8
{
    let byte = makePart().view()[1]
    return byte
}

func readViewUnderTry(ready: bool)->u64 fail
{
    let count = try tryMakePart(ready).view().count
    return count
}

// A '#move' parameter takes the result over instead of borrowing it.
func moveTemporary(bag: *TempBag, bytes: [..] const u8)
{
    bag.add(span(bytes))
}

#test
{
    var bag: TempBag = {}
    moveTemporary(ref bag, "ab")
    Swag.require(bag.spans[0].bytes[1] == 'b')
    Swag.require(viewThroughTemporarySpan() == 0)
    Swag.require(readOutcomesInStatement(true, "abc") == 32)
    Swag.require(readOutcomesInStatement(false, "abc") == 22)
    Swag.require(copyElement() == 21)
    Swag.require(boxPlain() == 4)
    Swag.require(passOwnerAsInterface() == 2)
    Swag.require(iterateTemporaryList() == 56)
    Swag.require(readFieldInStatement() == 29)
    Swag.require(passViewInStatement() == 8)
    Swag.require(copyCarrierField() == "whole")
    Swag.require(copyPlainField() == 3)
    Swag.require(nameTheOwner() == 11)
    Swag.require(iterateFieldOfTemporary() == 0)
    Swag.require(iterateViewOfTemporary() == 0)
}
