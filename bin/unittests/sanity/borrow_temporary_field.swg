#global private
// A call result dies at the end of its statement, and so do its fields and what its methods
// expose. Binding a view of either one is an error; reading through it in the statement is not.
struct BorrowTempPart
{
    head: s32
    data: [4] s32
}

impl BorrowTempPart
{
    mtd const view()->[..] const s32 => .data
    mtd const first()->*const s32 => ref .data[0]
    mtd const total()->s32 => .data[0] + .head
}

struct BorrowTempOwner
{
    part: BorrowTempPart
    list: [4] s32
    link: maybe *BorrowTempPart
}

impl BorrowTempOwner
{
    mtd opDrop()
    {
        .part.data[0] = -1
        .list[0]      = -1
    }

    mtd const listView()->[..] const s32 => .list
}

struct BorrowTempPlain
{
    part: BorrowTempPart
}

var g_BorrowTempValue: s32 = 3
var g_BorrowTempPart:  BorrowTempPart

#[Swag.NoInline]
func makeOwner()->BorrowTempOwner
{
    var result: BorrowTempOwner
    result.part.head    = g_BorrowTempValue
    result.part.data[0] = g_BorrowTempValue
    result.list[0]      = g_BorrowTempValue
    result.link         = ref g_BorrowTempPart
    return result
}

#[Swag.Inline]
func makeInlineOwner()->BorrowTempOwner
{
    return makeOwner()
}

#[Swag.NoInline]
func makePlain()->BorrowTempPlain
{
    var result: BorrowTempPlain
    result.part.head    = g_BorrowTempValue
    result.part.data[0] = g_BorrowTempValue
    return result
}

#[Swag.NoInline]
func forward(view: [..] const s32)->[..] const s32 => view

func bindFieldAddress()->s32
{
    let part = ref makeOwner().part     // swc-expected-error {{sanity_err_borrow_temporary}}
    return part.head
}

func bindInlineFieldAddress()->s32
{
    let part = ref makeInlineOwner().part     // swc-expected-error {{sanity_err_borrow_temporary}}
    return part.head
}

func bindFieldSlice()->s32
{
    let view = makeOwner().list[0 to 2]     // swc-expected-error {{sanity_err_borrow_temporary}}
    return view[0]
}

func bindMethodView()->s32
{
    let view = makeOwner().listView()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return view[0]
}

func bindFieldMethodView()->s32
{
    let view = makeOwner().part.view()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return view[0]
}

func bindFieldMethodAddress()->s32
{
    let first = makeOwner().part.first()     // swc-expected-error {{sanity_err_borrow_temporary}}
    return deref first
}

func bindForwardedView()->s32
{
    let view = forward(makeOwner().part.view())     // swc-expected-error {{sanity_err_borrow_temporary}}
    return view[0]
}

func assignFieldAddress()->bool
{
    var head: maybe *const s32
    head = ref makeOwner().part.head     // swc-expected-error {{sanity_err_borrow_temporary}}
    return head != null
}

func returnFieldAddress()->*const s32
{
    return ref makeOwner().part.head     // swc-expected-error {{sanity_err_borrow_temporary}}
}

// The result is still alive while its own statement runs, and a value read from it is a copy.
func readInStatement()->s32
{
    let total = makeOwner().part.total()
    let first = makeOwner().part.view()[0]
    let fwd   = forward(makeOwner().part.view())[0]
    let head  = makeOwner().part.head
    return total + first + fwd + head
}

// A pointer read from the result addresses storage of its own.
func readLinkedPart()->s32
{
    let link = unwrap makeOwner().link
    let data = ref (unwrap makeOwner().link).data[1]
    return link.head + deref data
}

// A loop keeps the result it visits until its end.
func visitField()->s32
{
    var total: s32
    for ref value in makeOwner().list
    {
        let seen = value
        total += deref seen
    }

    return total
}

// Nothing drops a result that owns nothing: its bytes stay in the frame.
func bindPlainField()->s32
{
    let part = ref makePlain().part
    return part.head
}

// A pointer field is a value: passing it hands over what it designates, not its slot.
#[Swag.NoInline]
func sameLink(link: maybe *BorrowTempPart)->maybe *BorrowTempPart => link

func passLink()->bool
{
    let link = sameLink(makeOwner().link)
    return link == ref g_BorrowTempPart
}

struct BorrowTempView
{
    late text: *const s32
    index:     s32
}

struct BorrowTempViews
{
    last: BorrowTempView
}

impl BorrowTempViews
{
    #[Swag.NoInline]
    mtd keep(value: #fwd BorrowTempView)
    {
        .last = #fwd value
    }
}

#[Swag.NoInline]
func makeView(source: *const s32)->BorrowTempView => {source, 2}

// The parameter takes over the content of the result, which views other storage.
func keepResult()->s32
{
    var views: BorrowTempViews
    views.keep(makeView(ref g_BorrowTempValue))
    return deref views.last.text + views.last.index
}

// The named owner is the correct form.
func bindNamedOwner()->s32
{
    let owner = makeOwner()
    let view  = forward(owner.part.view())
    return view[0]
}

#test
{
    Swag.require(readInStatement() == 15)
    Swag.require(readLinkedPart() == 0)
    Swag.require(visitField() == 3)
    Swag.require(bindPlainField() == 3)
    Swag.require(passLink())
    Swag.require(keepResult() == 5)
    Swag.require(bindNamedOwner() == 3)
}
