#global private

// Real-life example: plan a bakery oven shift with tray capacity, temperature
// setups, steam batches, and cooling time before the storefront opens.

struct BakeOrder
{
    sku:             string
    currentTrays:    s32
    targetTrays:     s32
    ovenTempC:       s32
    minutesPerBatch: s32
    coolingMinutes:  s32
    needsSteam:      bool
}

struct OvenSchedule
{
    batchCount:       s32
    steamBatchCount:  s32
    traysProduced:    s32
    setupCount:       s32
    setupMinutes:     s32
    bakeMinutes:      s32
    ovenBusyMinutes:  s32
    lastBakeMinute:   s32
    finalReadyMinute: s32
    opensOnTime:      bool
}

func maxS32(lhs, rhs: s32)->s32
{
    return lhs > rhs ? lhs : rhs
}

func minS32(lhs, rhs: s32)->s32
{
    return lhs < rhs ? lhs : rhs
}

func clampNeededTrays(order: BakeOrder)->s32
{
    let needed = order.targetTrays - order.currentTrays
    return needed > 0 ? needed : 0
}

func ceilDiv(value, divisor: s32)->s32
{
    return (value + divisor - 1) / divisor
}

func buildSchedule(orders: [..] const BakeOrder, trayCapacity: s32, shiftStartMinute: s32, openingMinute: s32)->OvenSchedule
{
    var result: OvenSchedule
    var currentMinute = shiftStartMinute
    var currentTemp   = -1

    for order in orders
    {
        let traysNeeded = clampNeededTrays(order)
        if traysNeeded == 0
        {
            continue
        }

        if currentTemp != order.ovenTempC
        {
            currentTemp         = order.ovenTempC
            result.setupCount   += 1
            result.setupMinutes += 12
            currentMinute       += 12
        }

        let totalBatches   = ceilDiv(traysNeeded, trayCapacity)
        var traysRemaining = traysNeeded

        for _ in cast(u32, totalBatches)
        {
            let traysThisBatch = minS32(traysRemaining, trayCapacity)
            traysRemaining -= traysThisBatch

            result.batchCount    += 1
            result.traysProduced += traysThisBatch
            result.bakeMinutes   += order.minutesPerBatch
            if order.needsSteam
            {
                result.steamBatchCount += 1
            }

            currentMinute += order.minutesPerBatch
        }

        result.finalReadyMinute = maxS32(result.finalReadyMinute, currentMinute + order.coolingMinutes)
    }

    result.lastBakeMinute  = currentMinute
    result.ovenBusyMinutes = currentMinute - shiftStartMinute
    result.opensOnTime     = result.finalReadyMinute <= openingMinute
    return result
}

// Bakery oven schedule with batches and cooling
#test
{
    const weekdayPrep: [4] BakeOrder =
        [
        BakeOrder{sku: "croissant", currentTrays: 4, targetTrays: 10, ovenTempC: 195, minutesPerBatch: 18, coolingMinutes: 25, needsSteam: true},
        BakeOrder{sku: "baguette", currentTrays: 0, targetTrays: 4, ovenTempC: 235, minutesPerBatch: 16, coolingMinutes: 15, needsSteam: true},
        BakeOrder{sku: "cinnamon-roll", currentTrays: 3, targetTrays: 7, ovenTempC: 180, minutesPerBatch: 20, coolingMinutes: 30, needsSteam: false},
        BakeOrder{sku: "muffin", currentTrays: 8, targetTrays: 8, ovenTempC: 175, minutesPerBatch: 19, coolingMinutes: 12, needsSteam: false}
        ]

    let weekdaySchedule = buildSchedule(weekdayPrep, 2, 240, 420)

    Swag.require(weekdaySchedule.batchCount == 7)
    Swag.require(weekdaySchedule.steamBatchCount == 5)
    Swag.require(weekdaySchedule.traysProduced == 14)
    Swag.require(weekdaySchedule.setupCount == 3)
    Swag.require(weekdaySchedule.setupMinutes == 36)
    Swag.require(weekdaySchedule.bakeMinutes == 126)
    Swag.require(weekdaySchedule.ovenBusyMinutes == 162)
    Swag.require(weekdaySchedule.lastBakeMinute == 402)
    Swag.require(weekdaySchedule.finalReadyMinute == 432)
    Swag.require(weekdaySchedule.opensOnTime == false)

    const marketPrep: [3] BakeOrder =
        [
        BakeOrder{sku: "berry-scone", currentTrays: 1, targetTrays: 7, ovenTempC: 190, minutesPerBatch: 15, coolingMinutes: 10, needsSteam: false},
        BakeOrder{sku: "focaccia", currentTrays: 0, targetTrays: 3, ovenTempC: 220, minutesPerBatch: 22, coolingMinutes: 20, needsSteam: false},
        BakeOrder{sku: "brioche", currentTrays: 2, targetTrays: 7, ovenTempC: 180, minutesPerBatch: 24, coolingMinutes: 35, needsSteam: true}
        ]

    let marketSchedule = buildSchedule(marketPrep, 3, 180, 390)

    Swag.require(marketSchedule.batchCount == 5)
    Swag.require(marketSchedule.steamBatchCount == 2)
    Swag.require(marketSchedule.traysProduced == 14)
    Swag.require(marketSchedule.setupCount == 3)
    Swag.require(marketSchedule.setupMinutes == 36)
    Swag.require(marketSchedule.bakeMinutes == 100)
    Swag.require(marketSchedule.ovenBusyMinutes == 136)
    Swag.require(marketSchedule.lastBakeMinute == 316)
    Swag.require(marketSchedule.finalReadyMinute == 351)
    Swag.require(marketSchedule.opensOnTime)
}
