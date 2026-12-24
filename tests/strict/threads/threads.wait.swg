#global #[Swag.StrictSafety]
#global private
using Core

// A wait that nobody owes has a time limit.

struct Queue
{
    lock:      Swag.Mutex
    condition: Swag.Condition
    slots:     Swag.Semaphore
}

func waitsForACondition(queue: *Queue)
    where waits Queue
{
    queue.condition.wait(ref queue.lock)     // swc-expected-error {{strict_err_unbounded_wait}}
}

func waitsForASlot(queue: *Queue)
    where waits Queue
{
    queue.slots.acquire()     // swc-expected-error {{strict_err_unbounded_wait}}
}

func locksByHand(queue: *Queue)
{
    queue.lock.lock()       // swc-expected-error {{strict_err_untrusted_operation}}
    queue.lock.unlock()     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: it takes a slot or not.
func triesASlot(queue: *Queue)->bool => queue.slots.tryAcquire()

// Right.
func locks(queue: *Queue)
{
    Swag.scopedLock(ref queue.lock)
}
