#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Cache")]
using Core

// An error can end under any lock, so that its end takes none. This is judged where a function fails.

#[Swag.Level("Cache")]
var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Count: u32

#[Swag.NoCopy]
struct Ticket
{
    number: u32
}

impl Ticket
{
    mtd opDrop()
        where locks Cache
    {
        Swag.scopedLock(ref g_Lock)
        g_Count += .number
    }
}

struct Stamp
{
    number: u32
}

impl Stamp
{
    mtd opPostCopy()
        where locks Cache
    {
        Swag.scopedLock(ref g_Lock)
        g_Count += .number
    }
}

struct StampError
{
    using base: Swag.BaseError
    stamp:      Stamp
}

struct TicketError
{
    using base: Swag.BaseError
    ticket:     Ticket
}

struct Message
{
    text:  string
    count: u32
}

impl Message
{
    mtd opDrop()
        where never locks
    {
        .count = 0
    }

    mtd opPostCopy()
    {
        .count += 1
    }
}

func givesATicket() fail
{
    fail TicketError{{"lost"}, {1}}     // swc-expected-error {{strict_err_lock_order}}
}

func copiesTheStamp(text: string) fail
{
    let error = StampError{{text}, {1}}
    fail error     // swc-expected-error {{strict_err_lock_order}}
}

func givesAnyValue(value: any) fail
{
    fail value     // swc-expected-error {{strict_err_lock_order}}
}

func givesAMadeValue() fail
{
    var error      = Message{"wrong", 1}
    let value: any = error
    fail value     // swc-expected-error {{strict_err_lock_order}}
}

// Right.
func givesAMessage() fail
{
    fail Message{"wrong", 1}
}

// Right.
func givesATexts(isLost: bool) fail
{
    if isLost
    {
        fail Swag.BaseError{"lost"}
    }

    fail Swag.SystemError{{"wrong"}, 3}
}

// Right: the error was judged where it was made.
func givesItAgain() fail
{
    catch givesAMessage() as error
    {
        g_Seen.store(1)
        fail error
    }
}

var g_Seen: Swag.AtomicValue!{u32}

// Right: the same, from an error that the function kept.
func givesItLater() fail
{
    var kept: Swag.Error
    catch givesAMessage() into kept
    if not kept.isEmpty()
    {
        g_Seen.store(1)
        fail kept.value()
    }
}

// Right: the error ends here, under the lock.
func drops()
{
    Swag.scopedLock(ref g_Lock)
    catch { try givesAMessage(); }
    g_Count += 1
}

// Right: a function that fails is called under a lock.
func failsUnderIt(text: string) fail
{
    Swag.scopedLock(ref g_Lock)
    try givesText(text)
    g_Count += 1
}

func givesText(text: string) fail
{
    if text.count > 3
    {
        fail Swag.BaseError{text}
    }
}
