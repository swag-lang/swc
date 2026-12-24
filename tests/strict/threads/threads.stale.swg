#global #[Swag.StrictSafety]
#global private
using Core

// A value read under a lock does not decide of a write under a later one.

struct Account
{
    #[Swag.Level("Account")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    balance: u32
    #[Swag.GuardedBy("lock")]
    names: Array!{String}
}

func takes(account: *Account, amount: u32)
{
    var balance = 0_u32
    scope
    {
        Swag.scopedLock(ref account.lock)
        balance = account.balance
    }

    if balance >= amount
    {
        Swag.scopedLock(ref account.lock)
        account.balance -= amount     // swc-expected-error {{strict_err_stale_value}}
    }
}

func writesOld(account: *Account)
{
    var balance = 0_u32
    scope
    {
        Swag.scopedLock(ref account.lock)
        balance = account.balance
    }

    Swag.scopedLock(ref account.lock)
    account.balance = balance + 1     // swc-expected-error {{strict_err_stale_value}}
}

// Right: it tests again.
func takesAgain(account: *Account, amount: u32)
{
    var isRich: bool
    scope
    {
        Swag.scopedLock(ref account.lock)
        isRich = account.balance >= amount
    }

    if not isRich
    {
        return
    }

    Swag.scopedLock(ref account.lock)
    if account.balance >= amount
    {
        account.balance -= amount
    }
}

// Right: it says that an old value is right here.
func saysIt(account: *Account)
{
    var balance = 0_u32
    scope
    {
        Swag.scopedLock(ref account.lock)
        balance = account.balance
    }

    Swag.scopedLock(ref account.lock)
    account.balance = Swag.stale(balance) + 1
}

// Right: what is shown does not write.
func shows(account: *Account)->u32
{
    Swag.scopedLock(ref account.lock)
    return account.balance
}
