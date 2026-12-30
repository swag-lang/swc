#global #[Swag.StrictSafety]
/*
--- Day 10: Balance Bots ---
You come upon a factory in which many robots are zooming around handing small microchips to each other.

Upon closer examination, you notice that each bot only proceeds when it has two microchips, and once it does, it gives each one to a different bot or puts it in a marked "output" bin. Sometimes, bots take microchips from "input" bins, too.

Inspecting one of the microchips, it seems like they each contain a single number; the bots must use some logic to decide what to do with each chip. You access the local control computer and download the bots' instructions (your puzzle input).

Some of the instructions specify that a specific-valued microchip should be given to a specific bot; the rest of the instructions indicate what a given bot should do with its lower-value or higher-value chip.

For example, consider the following instructions:

value 5 goes to bot 2
bot 2 gives low to bot 1 and high to bot 0
value 3 goes to bot 1
bot 1 gives low to output 1 and high to bot 0
bot 0 gives low to output 2 and high to output 0
value 2 goes to bot 2
Initially, bot 1 starts with a value-3 chip, and bot 2 starts with a value-2 chip and a value-5 chip.
Because bot 2 has two microchips, it gives its lower one (2) to bot 1 and its higher one (5) to bot 0.
Then, bot 1 has two microchips; it puts the value-2 chip in output 1 and gives the value-3 chip to bot 0.
Finally, bot 0 has two microchips; it puts the 3 in output 2 and the 5 in output 0.
In the end, output bin 0 contains a value-5 microchip, output bin 1 contains a value-2 microchip, and output bin 2 contains a value-3 microchip. In this configuration, bot number 2 is responsible for comparing value-5 microchips with value-2 microchips.

Based on your instructions, what is the number of the bot that is responsible for comparing value-61 microchips with value-17 microchips?

--- Part Two ---
What do you get if you multiply together the values of one chip in each of outputs 0, 1, and 2?
*/

using Core

private struct Target
{
    id:    u64
    isBot: bool
}

private struct Route
{
    low:  Target
    high: Target
}

private struct Bot
{
    count:   u64
    values:  [2] s32 = Swag.S32.Max
    output:  s32
    pending: Array!{Route}
}

private impl Bot
{
    mtd add(value: s32)
    {
        .values[.count] = value
        orderMinMax(ref .values[0], ref .values[1])
        .count += 1
    }

    mtd takeLow()->s32
    {
        let value = .values[0]
        .values[0] = .values[1]
        .count    -= 1
        return value
    }

    mtd takeHigh()->s32
    {
        let value = .count == 1 ? .values[0] : .values[1]
        .count -= 1
        return value
    }
}

private struct BotSimulation
{
    bots:        Array!{Bot}
    comparedBot: u64
}

private impl BotSimulation
{
    mtd addChip(id: u64, value: s32)
    {
        .bots.growResize(id + 1)
        let bot = ref .bots[id]
        bot.add(value)
        if bot.count == 2 and bot.values[0] == 17 and bot.values[1] == 61
        {
            .comparedBot = id
            Swag.assert(id == 47)
        }
    }

    mtd deliver(target: Target, value: s32)
    {
        if target.isBot
        {
            .addChip(target.id, value)
        }
        else
        {
            .bots[target.id].output = value
        }
    }

    mtd routeChips(id: u64, route: Route)
    {
        .bots.growResize(id + 1)
        if .bots[id].count != 2
        {
            .bots[id].pending.add(route)
            return
        }

        .bots.growResize(Math.max(route.low.id, route.high.id) + 1)
        let low = .bots[id].takeLow()
        .deliver(route.low, low)
        let high = .bots[id].takeHigh()
        .deliver(route.high, high)
        .runReady(route.low.id)
        .runReady(route.high.id)
    }

    mtd runReady(id: u64)
    {
        if .bots[id].count != 2 or .bots[id].pending.isEmpty()
        {
            return
        }

        // The routes can add bots and queue more routes. Run this snapshot without borrowing a slot.
        let pending = .bots[id].pending
        .bots[id].pending.clear()
        for route in pending
        {
            .routeChips(id, route)
        }
    }
}

func day10AB()
{
    let dataPath = Path.combine(Path.directoryName(#file), "10.txt")
    let lines    = expect File.readAllLines(dataPath)
    var values   = expect Parser.RegExp.create(#raw "value (\d+) goes to bot (\d+)")
    var routes   = expect Parser.RegExp.create(#raw "bot (\d+) gives low to (\w+) (\d+) and high to (\w+) (\d+)")
    var simulation: BotSimulation
    for line in lines
    {
        if values.match(deref line)
        {
            let id = expect StrConv.toU64(values[2])
            simulation.addChip(id, expect StrConv.toS32(values[1]))
            simulation.runReady(id)
        }
        else if routes.match(deref line)
        {
            let id   = expect StrConv.toU64(routes[1])
            let low  = Target{expect StrConv.toU64(routes[3]), routes[2] == "bot"}
            let high = Target{expect StrConv.toU64(routes[5]), routes[4] == "bot"}
            simulation.routeChips(id, {low, high})
        }
    }

    Swag.assert(simulation.comparedBot == 47)
    Swag.assert(simulation.bots[0].output * simulation.bots[1].output * simulation.bots[2].output == 2666)
}
