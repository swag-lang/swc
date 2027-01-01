#global #[Swag.StrictSafety]
#global private

using Core

func graphicsTickets(gpu: Gpu.IDevice, tickets: [..] Gpu.SubmitTicket)
{
    var list: Gpu.CommandList
    let lists: [1] *const Gpu.CommandList = [ref list]
    for ref ticket in tickets
    {
        deref ticket = expect gpu.submit({lists: lists})
    }
}

// A rendered target belongs to the presenter until its last sampling submission retires.
#test
{
    let device = expect Gpu.CpuDevice.open()
    defer Gpu.CpuDevice.close(device)
    var tickets: [9] Gpu.SubmitTicket
    graphicsTickets(device, tickets)
    var exchange: ViewTargetExchange
    let first  = exchange.reserve(0)
    let second = exchange.reserve(0)
    let third  = exchange.reserve(0)
    let fourth = exchange.reserve(0)
    Swag.require(first.isValid() and second.isValid() and third.isValid() and fourth.isValid())
    Swag.require(not exchange.reserve(0).isValid())

    var offeredAt = Time.monotonicTicks()
    Swag.require(not exchange.publishOffer(first, {1}, {.Compute, 3}, 1, 0, {}, ref offeredAt))
    Swag.require(not offeredAt)
    let before = Time.monotonicTicks()
    Swag.require(exchange.publishOffer(first, {1}, tickets[2], 1, 0, {}, ref offeredAt))
    Swag.require(offeredAt >= before and offeredAt <= Time.monotonicTicks())
    Swag.require(exchange.publish(second, {2}, tickets[4], 2, originRevision: 42))
    Swag.require(not exchange.take(2).lease.isValid())
    let earlier = exchange.take(4)
    let latest  = exchange.take(5)
    Swag.require(earlier.serial == 1 and earlier.target.id == 1 and earlier.ready.value == 3 and not earlier.originRevision)
    Swag.require(latest.serial == 2 and latest.target.id == 2 and latest.ready.value == 5 and latest.originRevision == 42)

    Swag.require(exchange.cancel(third, tickets[8]))
    Swag.require(not exchange.release(earlier.lease, {.Transfer, 8}))
    Swag.require(not exchange.release(earlier.lease, tickets[1]))
    let foreign = expect Gpu.CpuDevice.open()
    defer Gpu.CpuDevice.close(foreign)
    var alien: [8] Gpu.SubmitTicket
    graphicsTickets(foreign, alien)
    Swag.require(alien[7].value == tickets[7].value and not exchange.release(earlier.lease, alien[7]))
    Swag.require(exchange.release(earlier.lease, tickets[7]))
    Swag.require(not exchange.reserve(7).isValid())
    let reused = exchange.reserve(8)
    Swag.require(reused.slot == earlier.lease.slot and reused.generation != earlier.lease.generation)
    Swag.require(not exchange.release(earlier.lease))
    Swag.require(exchange.cancel(reused))
    Swag.require(exchange.release(latest.lease))
    Swag.require(exchange.cancel(fourth))
    Swag.require(not exchange.isDrained(8))
    Swag.require(exchange.isDrained(9))
    let draining = exchange.drainTicket()
    Swag.require(draining.ready and draining.ticket == tickets[8])
}

// A later completed frame supersedes unclaimed frames, including a late publication of an older request.
#test
{
    let device = expect Gpu.CpuDevice.open()
    defer Gpu.CpuDevice.close(device)
    var tickets: [7] Gpu.SubmitTicket
    graphicsTickets(device, tickets)
    var exchange: ViewTargetExchange
    let first  = exchange.reserve(0)
    let second = exchange.reserve(0)
    let third  = exchange.reserve(0)
    let fourth = exchange.reserve(0)
    // A lower request serial may publish after a higher one, with a later queue ticket.
    Swag.require(exchange.publish(second, {2}, tickets[1], 3, originRevision: 37))
    Swag.require(exchange.publish(first, {1}, tickets[4], 1, originRevision: 36))
    let waiting = exchange.queueStatus()
    Swag.require(waiting.offered == 2 and not waiting.held and not waiting.skipped)
    let shown = exchange.take(2)
    Swag.require(shown.serial == 3 and shown.target.id == 2 and shown.originRevision == 37)
    let retired = exchange.queueStatus()
    Swag.require(retired.skipped == 1 and retired.lastSkippedSerial == 1)
    Swag.require(not retired.offered and retired.held == 1)
    var overtakenAt = Time.monotonicTicks()
    Swag.require(exchange.publishOffer(third, {3}, tickets[2], 2, 0, {}, ref overtakenAt))
    Swag.require(not overtakenAt and not exchange.take(3).lease.isValid())
    let afterLateOffer = exchange.queueStatus()
    Swag.require(afterLateOffer.skipped == 2 and afterLateOffer.lastSkippedSerial == 2)
    Swag.require(not afterLateOffer.offered and afterLateOffer.held == 1)

    Swag.require(not exchange.reserve(2).isValid())
    let next = exchange.reserve(3)
    Swag.require(next.slot == third.slot and next.generation != third.generation)
    Swag.require(exchange.publish(next, {4}, tickets[5], 4))
    Swag.require(not exchange.reserve(4).isValid())
    exchange.discardReady()
    Swag.require(not exchange.take(6).lease.isValid())
    let discarded = exchange.queueStatus()
    Swag.require(discarded.skipped == afterLateOffer.skipped and discarded.lastSkippedSerial == afterLateOffer.lastSkippedSerial)
    Swag.require(not discarded.offered and discarded.held == 1)
    Swag.require(exchange.release(shown.lease, tickets[6]) and exchange.cancel(fourth))
    Swag.require(not exchange.queueStatus().held)
    Swag.require(not exchange.isDrained(6) and exchange.isDrained(7))
}

// Presenters on one device can hold frames from several views. A lease identifies only one view.
#test
{
    let device = expect Gpu.CpuDevice.open()
    defer Gpu.CpuDevice.close(device)
    var tickets: [2] Gpu.SubmitTicket
    graphicsTickets(device, tickets)
    var first, second: ViewTargetExchange
    let left = first.reserve(0)
    let right = second.reserve(0)

    Swag.require(not second.cancel(left), "a lease from another exchange canceled this reservation")
    Swag.require(not first.publish(right, {2}, tickets[1], 2))
    Swag.require(first.publish(left, {1}, tickets[0], 1))
    Swag.require(second.publish(right, {2}, tickets[1], 2))
    let leftFrame = first.take(tickets[1].value)
    let rightFrame = second.take(tickets[1].value)
    Swag.require(leftFrame.target.id == 1 and rightFrame.target.id == 2)
    Swag.require(not second.release(leftFrame.lease, tickets[1]))
    Swag.require(not first.release(rightFrame.lease, tickets[1]))
    Swag.require(not first.isDrained(tickets[1].value) and not second.isDrained(tickets[1].value))
    Swag.require(first.release(leftFrame.lease, tickets[1]))
    Swag.require(second.release(rightFrame.lease, tickets[1]))
    Swag.require(first.isDrained(tickets[1].value) and second.isDrained(tickets[1].value))
}
