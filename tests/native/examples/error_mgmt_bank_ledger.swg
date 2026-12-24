#global private

// Real-world error management scenario: a mini bank ledger with atomic
// transfers. Exercises the whole toolbox: typed fail errors carrying
// context, try-propagation, catch with 'as err' capture at call sites,
// defer #fail to roll back on failure, defer #nofail to commit on success.

const MaxAccounts = 8

enum BankErrorKind
{
    None
    UnknownAccount
    InsufficientFunds
    InvalidAmount
    FrozenAccount
}

struct BankError
{
    using base: Swag.BaseError
    kind:       BankErrorKind = BankErrorKind.None
    account:    s32 = -1
    amount:     s64 = 0
}

struct Account
{
    id:      s32
    balance: s64
    frozen:  bool
}

struct Transfer
{
    from:   s32
    dest:   s32
    amount: s64
}

struct Ledger
{
    accounts:   [MaxAccounts] Account
    committed:  s32
    rolledBack: s32
    totalOps:   s32
}

impl Ledger
{
    mtd reset()
    {
        for ref a, idx in .accounts
        {
            a.id      = cast(s32, idx)
            a.balance = 0
            a.frozen  = false
        }
        .committed  = 0
        .rolledBack = 0
        .totalOps   = 0
    }

    mtd findAccount(id: s32)->*Account fail
    {
        if id < 0 or id >= cast(s32, MaxAccounts)
        {
            var err: BankError
            err.message = "unknown account"
            err.kind    = .UnknownAccount
            err.account = id
            fail err
        }

        return ref .accounts[id]
    }

    mtd deposit(id: s32, amount: s64) fail
    {
        if amount <= 0
        {
            var err: BankError
            err.message = "invalid amount"
            err.kind    = .InvalidAmount
            err.account = id
            err.amount  = amount
            fail err
        }

        let acc = try .findAccount(id)
        if acc.frozen
        {
            var err: BankError
            err.message = "frozen account"
            err.kind    = .FrozenAccount
            err.account = id
            fail err
        }

        acc.balance += amount
        .totalOps   += 1
    }

    mtd withdraw(id: s32, amount: s64) fail
    {
        if amount <= 0
        {
            var err: BankError
            err.message = "invalid amount"
            err.kind    = .InvalidAmount
            err.account = id
            err.amount  = amount
            fail err
        }

        let acc = try .findAccount(id)
        if acc.frozen
        {
            var err: BankError
            err.message = "frozen account"
            err.kind    = .FrozenAccount
            err.account = id
            fail err
        }

        if acc.balance < amount
        {
            var err: BankError
            err.message = "insufficient funds"
            err.kind    = .InsufficientFunds
            err.account = id
            err.amount  = amount
            fail err
        }

        acc.balance -= amount
        .totalOps   += 1
    }

    mtd transfer(from: s32, dest: s32, amount: s64) fail
    {
        try .withdraw(from, amount)

        // Once the withdrawal succeeded, the rollback is registered so any
        // later failure restores the source balance.
        defer #fail
        {
            .accounts[from].balance += amount
            .rolledBack += 1
        }

        // Commit counter only moves when the whole transfer runs to the end.
        defer #nofail .committed += 1

        try .deposit(dest, amount)
    }

    mtd runBatch(ops: [..] const Transfer)->s32
    {
        var successes: s32 = 0
        for op in ops
        {
            var errOutcome: Swag.Error
            catch .transfer(op.from, op.dest, op.amount) into errOutcome
            let err = errOutcome.value()
            if err == null
            {
                successes += 1
            }
        }
        return successes
    }
}

// --- tests ---

#test
{
    var ledger: Ledger
    ledger.reset()
    var err2Outcome: Swag.Error
    catch ledger.deposit(0, 1000) into err2Outcome
    let err2 = err2Outcome.value()
    Swag.require(err2 == null)
    Swag.require(ledger.accounts[0].balance == 1000)
    Swag.require(ledger.totalOps == 1)
}

#test
{
    var ledger: Ledger
    ledger.reset()
    var err3Outcome: Swag.Error
    catch ledger.deposit(99, 10) into err3Outcome
    let err3 = err3Outcome.value()
    Swag.require(err3 != null)
    let err = assume cast(BankError, err3)
    Swag.require(err.kind == .UnknownAccount)
    Swag.require(err.account == 99)
    Swag.require(err.message == "unknown account")
}

#test
{
    var ledger: Ledger
    ledger.reset()
    var err4Outcome: Swag.Error
    catch ledger.deposit(0, 0) into err4Outcome
    let err4 = err4Outcome.value()
    Swag.require(err4 != null)
    let err = assume cast(BankError, err4)
    Swag.require(err.kind == .InvalidAmount)
}

#test
{
    var ledger: Ledger
    ledger.reset()
    var err5Outcome: Swag.Error
    catch ledger.withdraw(0, 50) into err5Outcome
    let err5 = err5Outcome.value()
    Swag.require(err5 != null)
    let err = assume cast(BankError, err5)
    Swag.require(err.kind == .InsufficientFunds)
    Swag.require(err.amount == 50)
}

#test
{
    var ledger: Ledger
    ledger.reset()
    ledger.accounts[0].frozen = true
    var err6Outcome: Swag.Error
    catch ledger.deposit(0, 100) into err6Outcome
    let err6 = err6Outcome.value()
    Swag.require(err6 != null)
    let err = assume cast(BankError, err6)
    Swag.require(err.kind == .FrozenAccount)
    Swag.require(err.account == 0)
}

// Successful transfer: balances move, commit counter increments, no rollback.
#test
{
    var ledger: Ledger
    ledger.reset()
    catch ledger.deposit(0, 1000)
    var err7Outcome: Swag.Error
    catch ledger.transfer(0, 1, 300) into err7Outcome
    let err7 = err7Outcome.value()
    Swag.require(err7 == null)
    Swag.require(ledger.accounts[0].balance == 700)
    Swag.require(ledger.accounts[1].balance == 300)
    Swag.require(ledger.committed == 1)
    Swag.require(ledger.rolledBack == 0)
}

// Deposit leg fails: defer #fail fires, source balance restored, rolledBack bumps.
#test
{
    var ledger: Ledger
    ledger.reset()
    catch ledger.deposit(0, 1000)
    ledger.accounts[1].frozen = true
    var err8Outcome: Swag.Error
    catch ledger.transfer(0, 1, 300) into err8Outcome
    let err8 = err8Outcome.value()
    Swag.require(err8 != null)
    let err = assume cast(BankError, err8)
    Swag.require(err.kind == .FrozenAccount)
    Swag.require(err.account == 1)
    Swag.require(ledger.accounts[0].balance == 1000)
    Swag.require(ledger.accounts[1].balance == 0)
    Swag.require(ledger.committed == 0)
    Swag.require(ledger.rolledBack == 1)
}

// Withdraw leg fails before either defer is registered, so no rollback fires.
#test
{
    var ledger: Ledger
    ledger.reset()
    catch ledger.deposit(0, 100)
    var err9Outcome: Swag.Error
    catch ledger.transfer(0, 1, 500) into err9Outcome
    let err9 = err9Outcome.value()
    Swag.require(err9 != null)
    let err = assume cast(BankError, err9)
    Swag.require(err.kind == .InsufficientFunds)
    Swag.require(ledger.accounts[0].balance == 100)
    Swag.require(ledger.accounts[1].balance == 0)
    Swag.require(ledger.committed == 0)
    Swag.require(ledger.rolledBack == 0)
}

// Two back-to-back successful transfers without the batch helper.
#test
{
    var ledger: Ledger
    ledger.reset()
    catch ledger.deposit(0, 1000)
    var err10Outcome: Swag.Error
    catch ledger.transfer(0, 1, 100) into err10Outcome
    let err10 = err10Outcome.value()
    Swag.require(err10 == null)
    Swag.require(ledger.committed == 1)
    var err11Outcome: Swag.Error
    catch ledger.transfer(0, 1, 200) into err11Outcome
    let err11 = err11Outcome.value()
    Swag.require(err11 == null)
    Swag.require(ledger.committed == 2)
}

// Two back-to-back successful transfers via runBatch.
#test
{
    var ledger: Ledger
    ledger.reset()
    catch ledger.deposit(0, 1000)
    catch ledger.deposit(2, 500)

    var simple: [2] Transfer
    simple[0] = Transfer{0, 1, 100}
    simple[1] = Transfer{2, 3, 200}
    let n0 = ledger.runBatch(simple)
    Swag.require(n0 == 2)
    Swag.require(ledger.committed == 2)
}

// Mixed batch: successes commit, failures roll back (when past the withdraw).
#test
{
    var ledger: Ledger
    ledger.reset()
    catch ledger.deposit(0, 1000)
    catch ledger.deposit(2, 500)

    var ops: [4] Transfer
    ops[0] = Transfer{0, 1, 100}
    ops[1] = Transfer{0, 99, 50}
    ops[2] = Transfer{2, 3, 200}
    ops[3] = Transfer{0, 1, 10000}

    let n = ledger.runBatch(ops)
    Swag.require(n == 2)
    Swag.require(ledger.committed == 2)
    Swag.require(ledger.rolledBack == 1)
    Swag.require(ledger.accounts[0].balance == 900)
    Swag.require(ledger.accounts[1].balance == 100)
    Swag.require(ledger.accounts[2].balance == 300)
    Swag.require(ledger.accounts[3].balance == 200)
}

// 'catch { ... } as err' captures the error (null on success) and dismisses it.
#test
{
    var ledger: Ledger
    ledger.reset()
    catch ledger.deposit(0, 100)
    var err12Outcome: Swag.Error
    catch ledger.transfer(0, 1, 500) into err12Outcome
    let err12 = err12Outcome.value()
    Swag.require(err12 != null)
    Swag.require(ledger.accounts[0].balance == 100)
    Swag.require(ledger.rolledBack == 0)
}

// Block-level catch: multiple failing calls under a single boundary.
// The block aborts on the first failure; later statements are skipped.
func verifyBlockCatch()
{
    var ledger: Ledger
    ledger.reset()

    var errAOutcome: Swag.Error
    catch {
        try ledger.deposit(0, 200)
        try ledger.deposit(1, 300)
        try ledger.withdraw(0, 50)
    } into errAOutcome
    let errA = errAOutcome.value()

    Swag.assert(errA == null)
    Swag.assert(ledger.accounts[0].balance == 150)
    Swag.assert(ledger.accounts[1].balance == 300)

    var errBOutcome: Swag.Error
    catch {
        try ledger.deposit(0, 100)
        try ledger.withdraw(5, 999)
        try ledger.deposit(1, 100)
    } into errBOutcome
    let errB = errBOutcome.value()

    Swag.assert(errB != null)
    let ev = assume cast(BankError, errB)
    Swag.assert(ev.kind == .InsufficientFunds)
    Swag.assert(ledger.accounts[0].balance == 250)
    Swag.assert(ledger.accounts[1].balance == 300)
}

#test
{
    verifyBlockCatch()
}
