#global private

// A telemetry pipeline where `where` constraints keep math on floating-point
// channels, gate fixed-size algorithms by compile-time window sizes, and make
// unit-specific helper methods reject mixed units before code is generated.

struct Celsius {}
struct PercentHumidity {}
struct Kilopascal {}

struct SafeBand!{T}
    where T == f32 or T == f64
{
    low:  T
    high: T
}

func clampToBand!{T}(value: T, band: SafeBand!{T})->T
    where T == f32 or T == f64
{
    if value < band.low
    {
        return band.low
    }
    if value > band.high
    {
        return band.high
    }
    return value
}

func interpolate!{T, U = T}(a: T, b: U, ratio: T)->T
    where T == U
    where T == f32 or T == f64
{
    return a + (b - a) * ratio
}

struct TelemetrySeries!{Unit, T, Count: s32}
    where Count >= 2
    where T == f32 or T == f64
{
    name:    string
    scale:   T
    offset:  T
    band:    SafeBand!{T}
    samples: [Count] T
    next:    s32
    filled:  s32
}

impl TelemetrySeries
{
    func ingest(me, raw: T)->T
    {
        let calibrated = clampToBand(raw * .scale + .offset, .band)
        .samples[.next] = calibrated
        .next = (.next + 1) % Count
        if .filled < Count
        {
            .filled += 1
        }
        return calibrated
    }

    func sample!{Index: s32}(const me)->T
        where Index >= 0
        where Index < Count
    {
        return .samples[Index]
    }

    func average(const me)->T
        where Count >= 2
    {
        var total: T = 0
        for var i = 0; i < .filled; i += 1
        {
            total += .samples[i]
        }
        return total / cast(T, .filled)
    }

    func movingMidpoint(const me)->T
        where Count >= 3
    {
        let oldestIndex = .next % Count
        let newestIndex = (.next + Count - 1) % Count
        return interpolate!{T}(.samples[oldestIndex], .samples[newestIndex], cast(T, 0.5))
    }

    func sameUnit!{U = Unit}(const me, other: U)->bool
        where Unit == U
    {
        return true
    }

    func drift!{U = T}(const me, baseline: U)->T
        where T == U
    {
        return .average() - baseline
    }

    func midpoint!{U = T}(const me, left: U, right: U)->T
        where T == U
    {
        return interpolate!{T}(left, right, cast(T, 0.5))
    }
}

#test
{
    var temperature: TelemetrySeries!{Celsius, f32, 3} =
        {
        name: "temperature",
        scale: 1.0,
        offset: 0.0,
        band: {low: -40.0, high: 120.0},
        samples: [0.0_f32, 0.0, 0.0],
        next: 0,
        filled: 0
        }

    Swag.require(temperature.ingest(18.0_f32) == 18.0_f32)
    Swag.require(temperature.ingest(21.0_f32) == 21.0_f32)
    Swag.require(temperature.ingest(24.0_f32) == 24.0_f32)

    Swag.require(temperature.sample!{0}() == 18.0_f32)
    Swag.require(temperature.average() == 21.0_f32)
    Swag.require(temperature.movingMidpoint() == 21.0_f32)
    Swag.require(temperature.sameUnit(Celsius{}))
    Swag.require(temperature.drift(20.0_f32) == 1.0_f32)
    Swag.require(temperature.midpoint(12.0_f32, 16.0_f32) == 14.0_f32)
}

#test
{
    var temperature: TelemetrySeries!{Celsius, f32, 3} =
        {
        name: "temperature",
        scale: 1.0,
        offset: 0.0,
        band: {low: -40.0, high: 120.0},
        samples: [18.0_f32, 21.0, 24.0],
        next: 0,
        filled: 3
        }

    Swag.require(temperature.ingest(30.0_f32) == 30.0_f32)
    Swag.require(temperature.sample!{0}() == 30.0_f32)
    Swag.require(temperature.average() == 25.0_f32)
    Swag.require(temperature.movingMidpoint() == 25.5_f32)
}

#test
{
    var humidity: TelemetrySeries!{PercentHumidity, f64, 4} =
        {
        name: "humidity",
        scale: 1.0,
        offset: 0.0,
        band: {low: 0.0, high: 100.0},
        samples: [0.0_f64, 0.0, 0.0, 0.0],
        next: 0,
        filled: 0
        }

    Swag.require(humidity.ingest(40.0_f64) == 40.0_f64)
    Swag.require(humidity.ingest(55.0_f64) == 55.0_f64)
    Swag.require(humidity.ingest(72.0_f64) == 72.0_f64)
    Swag.require(humidity.ingest(88.0_f64) == 88.0_f64)

    Swag.require(humidity.average() == 63.75_f64)
    Swag.require(humidity.midpoint(50.0_f64, 90.0_f64) == 70.0_f64)
}

#test
{
    var pressure: TelemetrySeries!{Kilopascal, f64, 3} =
        {
        name: "pressure",
        scale: 0.1,
        offset: 90.0,
        band: {low: 90.0, high: 110.0},
        samples: [0.0_f64, 0.0, 0.0],
        next: 0,
        filled: 0
        }

    Swag.require(pressure.ingest(40.0_f64) == 94.0_f64)
    Swag.require(pressure.ingest(100.0_f64) == 100.0_f64)
    Swag.require(pressure.ingest(160.0_f64) == 106.0_f64)
    Swag.require(pressure.average() == 100.0_f64)
    Swag.require(pressure.movingMidpoint() == 100.0_f64)
}
