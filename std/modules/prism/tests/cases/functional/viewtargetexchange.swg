#global private

// A rendered target belongs to the presenter until its last sampling submission retires.
#test
{
    var exchange: ViewTargetExchange
    let first  = exchange.reserve(0)
    let second = exchange.reserve(0)
    let third  = exchange.reserve(0)
    Swag.require(first.isValid() and second.isValid() and third.isValid())
    Swag.require(not exchange.reserve(0).isValid())

    Swag.require(not exchange.publish(first, {1}, {.Compute, 3}, 1))
    Swag.require(exchange.publish(first, {1}, {.Graphics, 3}, 1))
    Swag.require(exchange.publish(second, {2}, {.Graphics, 5}, 2))
    Swag.require(not exchange.take(2).lease.isValid())
    let earlier = exchange.take(4)
    let latest  = exchange.take(5)
    Swag.require(earlier.serial == 1 and earlier.target.id == 1 and earlier.ready.value == 3)
    Swag.require(latest.serial == 2 and latest.target.id == 2 and latest.ready.value == 5)

    Swag.require(exchange.cancel(third, {.Graphics, 9}))
    Swag.require(not exchange.release(earlier.lease, {.Transfer, 8}))
    Swag.require(not exchange.release(earlier.lease, {.Graphics, 2}))
    Swag.require(exchange.release(earlier.lease, {.Graphics, 8}))
    Swag.require(not exchange.reserve(7).isValid())
    let reused = exchange.reserve(8)
    Swag.require(reused.slot == earlier.lease.slot and reused.generation != earlier.lease.generation)
    Swag.require(not exchange.release(earlier.lease))
    Swag.require(exchange.cancel(reused))
    Swag.require(exchange.release(latest.lease))
    Swag.require(not exchange.isDrained(8))
    Swag.require(exchange.isDrained(9))
}

// A later completed frame supersedes unclaimed frames, including a late publication of an older request.
#test
{
    var exchange: ViewTargetExchange
    let first  = exchange.reserve(0)
    let second = exchange.reserve(0)
    let third  = exchange.reserve(0)
    Swag.require(exchange.publish(first, {1}, {.Graphics, 1}, 1))
    Swag.require(exchange.publish(second, {2}, {.Graphics, 2}, 3))
    let shown = exchange.take(2)
    Swag.require(shown.serial == 3 and shown.target.id == 2)
    Swag.require(exchange.publish(third, {3}, {.Graphics, 3}, 2))
    Swag.require(not exchange.take(3).lease.isValid())

    let next = exchange.reserve(3)
    Swag.require(next.slot == first.slot and next.generation != first.generation)
    Swag.require(exchange.publish(next, {4}, {.Graphics, 4}, 4))
    exchange.discardReady()
    Swag.require(not exchange.take(4).lease.isValid())
    Swag.require(exchange.release(shown.lease, {.Graphics, 5}))
    Swag.require(exchange.isDrained(5))
}
