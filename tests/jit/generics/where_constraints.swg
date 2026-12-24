#global private

struct Range!{T}
    where T == f32 or T == f64
{
    min: T
    max: T
}

func clampToRange!{T}(value: T, bounds: Range!{T})->T
    where T == f32 or T == f64
{
    if value < bounds.min
    {
        return bounds.min
    }
    if value > bounds.max
    {
        return bounds.max
    }
    return value
}

func lerp!{T, U = T}(a: T, b: U, ratio: T)->T
    where T == U
    where T == f32 or T == f64
{
    return a + (b - a) * ratio
}

func severity!{T}(delta: T)->u8
    where T == s32 or T == s64
{
    if delta >= 50
    {
        return 3
    }
    if delta >= 10
    {
        return 2
    }
    return 1
}

func severity!{T}(delta: T)->u8
    where T == f32 or T == f64
{
    if delta >= 5.0
    {
        return 3
    }
    if delta >= 1.0
    {
        return 2
    }
    return 1
}

struct MovingWindow!{T, Count: s32}
    where Count > 0
    where T == f32 or T == f64
{
    values: [Count] T
    next:   s32
    filled: s32
}

impl MovingWindow
{
    func push(me, value: T)
    {
        .values[.next] = value
        .next = (.next + 1) % Count
        if .filled < Count
        {
            .filled += 1
        }
    }

    func at!{Index: s32}(const me)->T
        where Index >= 0
        where Index < Count
    {
        return .values[Index]
    }

    func echoTyped!{U = T}(const me, value: U)->U
        where T == U
    {
        return value
    }

    func average(const me)->T
        where Count >= 2
    {
        var total: T = 0
        for var i = 0; i < .filled; i += 1
        {
            total += .values[i]
        }
        return total / cast(T, .filled)
    }
}

struct SensorChannel!{T, Count: s32}
    where Count > 0
    where T == f32 or T == f64
{
    scale:  T
    offset: T
    safe:   Range!{T}
    window: MovingWindow!{T, Count}
}

impl SensorChannel
{
    func ingest(me, raw: T)->T
    {
        let adjusted = clampToRange(raw * .scale + .offset, .safe)
        .window.push(adjusted)
        return adjusted
    }

    func deviation!{U = T}(const me, baseline: U)->T
        where T == U
    {
        return .window.average() - baseline
    }

    func latest(const me)->T
        where Count > 0
    {
        let index = (.window.next + Count - 1) % Count
        return .window.values[index]
    }
}

#test
{
    let safe: Range!{f64} = {min: -10.0, max: 10.0}
    Swag.require(clampToRange(-15.0_f64, safe) == -10.0_f64)
    Swag.require(clampToRange(6.0_f64, safe) == 6.0_f64)
    Swag.require(clampToRange(15.0_f64, safe) == 10.0_f64)

    Swag.require(lerp(10.0_f64, 20.0_f64, 0.25_f64) == 12.5_f64)

    Swag.require(severity(5_s32) == 1)
    Swag.require(severity(15_s64) == 2)
    Swag.require(severity(1.5_f32) == 2)
    Swag.require(severity(8.0_f64) == 3)
}

#test
{
    var window: MovingWindow!{f32, 3} = {values: [0.0_f32, 0.0, 0.0], next: 0, filled: 0}

    window.push(10.0)
    window.push(20.0)
    window.push(30.0)

    Swag.require(window.at!{1}() == 20.0_f32)
    Swag.require(window.echoTyped(99.0_f32) == 99.0_f32)
    Swag.require(window.average() == 20.0_f32)

    window.push(40.0)
    Swag.require(window.at!{0}() == 40.0_f32)
    Swag.require(window.average() == 30.0_f32)
}

#test
{
    var channel: SensorChannel!{f32, 2} =
        {
        scale: 1.0,
        offset: 0.0,
        safe: {min: 0.0, max: 100.0},
        window: {values: [0.0_f32, 0.0], next: 0, filled: 0}
        }

    Swag.require(channel.ingest(10.0_f32) == 10.0_f32)
    Swag.require(channel.ingest(150.0_f32) == 100.0_f32)
    Swag.require(channel.latest() == 100.0_f32)
    Swag.require(channel.window.average() == 55.0_f32)
    Swag.require(channel.deviation(50.0_f32) == 5.0_f32)
}
