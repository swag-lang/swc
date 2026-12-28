#global private

func pause()
{
    var mutex: Swag.Mutex
    var never: Swag.Condition
    mutex.lock()
    discard never.waitFor(ref mutex, 1)
    mutex.unlock()
}

// A holder that outlasts the spin sends the other threads to sleep, so losing one wake would leave
// this test hanging.
#test
{
    const Lanes  = 8_u64
    const Rounds = 2000_u64
    var lock:  Swag.RWLock
    var value: u64
    parallel for |ref lock, ref value| lane in Lanes
    {
        for round in Rounds
        {
            if (round + lane) % 4 == 0
            {
                lock.lock()
                let seen = value
                if round % 256 == 0
                {
                    pause()
                }

                value = seen + 1
                lock.unlock()
            }
            else
            {
                lock.lockShared()
                let seen = value
                if round % 256 == 0
                {
                    pause()
                }

                Swag.require(value == seen, "a writer ran beside a reader")
                lock.unlockShared()
            }
        }
    }

    Swag.require(value == Lanes * Rounds / 4)
    Swag.require(lock.tryLock(), "every holder released the lock")
    lock.unlock()
}

// The next owner may destroy a lock as soon as it is free: a release touches it no more.
#test
{
    // Without a pool, the spawning thread would run the task and wait for itself.
    if Swag.workerCount() == 0
    {
        return
    }

    for _ in 2000
    {
        var mutex: Swag.Mutex
        var held:  bool
        var tasks: Swag.TaskGroup
        mutex.lock()
        tasks.spawn(func|ref mutex, ref held|()
        {
            mutex.lock()
            held = true
            mutex.unlock()
        })
        Swag.require(not held)
        mutex.unlock()
        tasks.wait()
        Swag.require(held)
    }
}

private struct Account
{
    lock:   Swag.Mutex
    amount: s64
}

private func move(from, into: *Account, amount: s64)
{
    Swag.lockAll(ref from.lock, ref into.lock)
    from.amount -= amount
    into.amount += amount
}

// Two tasks that lock the same objects, each one in its own order, do not wait for each other.
#test
{
    var left  = Account{amount: 100}
    var right = Account{amount: 100}
    parallel for |ref left, ref right| i in 2000
    {
        if i & 1
        {
            move(ref left, ref right, 1)
        }
        else
        {
            move(ref right, ref left, 1)
        }
    }

    // The same object is locked once.
    move(ref left, ref left, 5)
    Swag.require(left.amount == 100 and right.amount == 100)
    Swag.require(left.lock.tryLock() and right.lock.tryLock())
    left.lock.unlock()
    right.lock.unlock()
}
