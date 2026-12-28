#global #[Swag.StrictSafety]
#global private
using Core

// An old value follows the variables, the calls, the loops and the tests.

struct Account
{
    #[Swag.Level("Account")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    balance: u32
    #[Swag.GuardedBy("lock")]
    limit: u32
    #[Swag.GuardedBy("lock")]
    names: Array!{u32}
}

struct Seen
{
    balance: u32
    other:   u32
}

#[Swag.Level("Table")]
var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Table: [4] u32

private func half(value: u32)->u32 => value / 2

func throughAStruct(account: *Account)
{
    var seen: Seen
    scope
    {
        Swag.scopedLock(ref account.lock)
        seen.balance = account.balance
    }

    Swag.scopedLock(ref account.lock)
    account.balance = seen.balance     // swc-expected-error {{strict_err_stale_value}}
}

func throughACall(account: *Account)
{
    var seen = 0_u32
    scope
    {
        Swag.scopedLock(ref account.lock)
        seen = half(account.balance)
    }

    Swag.scopedLock(ref account.lock)
    account.balance -= half(seen)     // swc-expected-error {{strict_err_stale_value}}
}

func onTheNextTurn(account: *Account)
{
    var seen = 0_u32
    for _ in 3
    {
        Swag.scopedLock(ref account.lock)
        account.balance = seen     // swc-expected-error {{strict_err_stale_value}}
        seen = account.balance + 1
    }
}

func throughACollection(account: *Account)
{
    var last = 0_u64
    scope
    {
        Swag.scopedLock(ref account.lock)
        last = account.names.count
    }

    Swag.scopedLock(ref account.lock)
    account.names[last - 1] = 2     // swc-expected-error {{strict_err_stale_value}}
}

func ofTheProgram()
{
    var first = 0_u32
    scope
    {
        Swag.scopedLock(ref g_Lock)
        first = g_Table[0]
    }

    if first == 0
    {
        Swag.scopedLock(ref g_Lock)
        g_Table[0] = 1     // swc-expected-error {{strict_err_stale_value}}
    }
}

func leavesEarly(account: *Account, amount: u32)
{
    scope
    {
        Swag.scopedLock(ref account.lock)
        if account.balance < amount
        {
            return
        }
    }

    Swag.scopedLock(ref account.lock)
    account.balance -= amount     // swc-expected-error {{strict_err_stale_value}}
}

func splitInAClosure() fail
{
    var total: Swag.AtomicValue!{u32}
    var group: Swag.TaskGroup
    group.spawn(func|ref total|()
    {
        let seen = total.load()
        total.store(seen * 2)     // swc-expected-error {{strict_err_stale_value}}
    })
    try group.join()
}

// Right: it reads again in the same variable.
func readsAgain(account: *Account)->u32
{
    var seen = 0_u32
    scope
    {
        Swag.scopedLock(ref account.lock)
        seen = account.balance
    }

    let result = seen
    Swag.scopedLock(ref account.lock)
    seen = account.balance
    account.balance = seen + 1
    return result
}

// Right: each turn has its own scope.
func inEachTurn(account: *Account)
{
    for _ in 3
    {
        Swag.scopedLock(ref account.lock)
        if account.balance > 1
        {
            account.balance -= 1
        }
    }
}

// Right: one storage decides of another one.
func anotherStorage(account: *Account)
{
    var seen = 0_u32
    scope
    {
        Swag.scopedLock(ref account.lock)
        seen = account.limit
    }

    Swag.scopedLock(ref account.lock)
    account.balance = seen
}

// Right: what an index tested before does not decide of what comes after.
func afterAnIndex(account: *Account)->u32
{
    var seen = 0_u32
    scope
    {
        Swag.scopedLock(ref account.lock)
        seen = account.names[0]
    }

    Swag.scopedLock(ref account.lock)
    account.names.clear()
    return seen
}

// Right: an answer after a wait on another atomic.
func signals(ready, done: *Swag.AtomicValue!{u32})
{
    if ready.load() != 0
    {
        done.store(1)
    }

    ready.store(0)
}

// Right: a loop that stops when there is nothing left.
func untilTheEnd(account: *Account)
{
    for
    {
        Swag.scopedLock(ref account.lock)
        if account.limit == 0
        {
            return
        }

        account.limit   -= 1
        account.balance += 1
    }
}

func afterAWait(account: *Account, change: *Swag.Condition)
{
    Swag.scopedLock(ref account.lock)
    let seen = account.balance
    discard change.waitFor(ref account.lock, 10)
    account.balance = seen + 1     // swc-expected-error {{strict_err_stale_value}}
}

// Right: it looks again after each wait.
func waitsForMore(account: *Account, change: *Swag.Condition)
{
    Swag.scopedLock(ref account.lock)
    while account.balance == 0
    {
        discard change.waitFor(ref account.lock, 10)
    }

    account.balance -= 1
}
