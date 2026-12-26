#global internal

using Core, Core.Math, Prism

// Four adjacent 8,192 meter regions at a large offset exercise a shared lattice and rebasing.
const FinestCellMeters = 256_u32
const RootLevel        = 5_u8
const RegionCells      = 1_s32 << RootLevel
const Origin           = WorldCell{-1_000_000, 1_000_000}
const SampleMeters     = 8_f32
const MapSide          = 2051_u32     // 2,049 samples of the square and one apron sample on each side.

// Deterministic fixtures with different silhouettes and surface colors.
enum Landscape
{
    Alpine
    Canyon
}

func blend(a, b, t: f32)->f32 => a + (b - a) * t

func ramp(low, high, value: f32)->f32
{
    let t = Math.clamp((value - low) / (high - low), 0_f32, 1_f32)
    return t * t * (3 - 2 * t)
}

func lattice(x, z, seed: s32)->f32
{
    var h = cast #bit (u32, x * 1619 + z * 31337 + seed * 6971)
    h ^= h << 13
    h ^= h >> 17
    h ^= h << 5
    return cast(f32, h & 0xFFFF) / 65535
}

func noise(x, z: f32, seed: s32)->f32
{
    let ix = cast(s32, Math.floor(x))
    let iz = cast(s32, Math.floor(z))
    let tx = ramp(0, 1, x - ix)
    let tz = ramp(0, 1, z - iz)
    let a  = blend(lattice(ix, iz, seed), lattice(ix + 1, iz, seed), tx)
    let b  = blend(lattice(ix, iz + 1, seed), lattice(ix + 1, iz + 1, seed), tx)
    return blend(a, b, tz)
}

func detail(x, z: f32, seed: s32)->f32
{
    return 0.53 * noise(x, z, seed) +
           0.27 * noise(x * 2.13, z * 2.13, seed + 11) +
           0.13 * noise(x * 4.77, z * 4.77, seed + 23) +
           0.07 * noise(x * 10.1, z * 10.1, seed + 31)
}

func ridge(x, z: f32, seed: s32)->f32
{
    let a = 1 - Math.abs(2 * noise(x, z, seed) - 1)
    let b = 1 - Math.abs(2 * noise(x * 2.3, z * 2.3, seed + 19) - 1)
    let c = 1 - Math.abs(2 * noise(x * 5.2, z * 5.2, seed + 37) - 1)
    return 0.62 * a * a + 0.26 * b * b + 0.12 * c * c
}

func alpineRiver(z: f32)->f32
{
    return 7980 + 420 * Math.sin(z * 0.00052) + 145 * Math.sin(z * 0.0016)
}

func alpineElevation(x, z: f32)->f32
{
    let bank    = Math.abs(x - alpineRiver(z))
    let flank   = ramp(380, 2600, bank)
    let low     = 235 + 0.016 * (16384 - z) + 48 * noise(x * 0.001, z * 0.001, 41)
    let meander = (noise(x * 0.00042, z * 0.00042, 17) - 0.5) * 1120
    let spine   = ridge((x + meander) * 0.00053, (z - meander) * 0.00068, 61)
    let massif  = 0.42 + 0.58 * noise(x * 0.00028, z * 0.00028, 73)
    let rocky   = flank * (340 + 2350 * massif * spine)
    let moraine = ramp(85, 480, bank) * 105 * detail(x * 0.0025, z * 0.0025, 107)
    return low + rocky + moraine + 28 * (detail(x * 0.008, z * 0.008, 331) - 0.5) - 12 * (1 - ramp(35, 100, bank))
}

func canyonRiver(z: f32)->f32
{
    return 8170 + 620 * Math.sin(z * 0.00047) + 215 * Math.sin(z * 0.00137)
}

func canyonElevation(x, z: f32)->f32
{
    let bank     = Math.abs(x - canyonRiver(z))
    let branchA  = Math.abs(z - (6050 + (x - 8200) * 0.61 + 280 * Math.sin(x * 0.0012)))
    let branchB  = Math.abs(z - (10300 - (x - 8200) * 0.48 + 190 * Math.sin(x * 0.00145)))
    let channels = Math.min(bank, Math.min(branchA * 1.65 + 100, branchB * 2.1 + 160))
    let erosion  = (detail(x * 0.0028, z * 0.0028, 151) - 0.5) * 260
    let edge     = channels + erosion * ramp(40, 350, channels)
    let terraces = 125 * ramp(95, 235, edge) + 185 * ramp(290, 420, edge) +
                   110 * ramp(490, 570, edge) + 210 * ramp(655, 835, edge)
    let badlands = 155 * ridge(x * 0.0018, z * 0.0022, 183) * ramp(260, 730, channels)
    let plateau  = 95 * detail(x * 0.00075, z * 0.00075, 181) * ramp(650, 1550, channels)
    return 170 + 0.0035 * (16384 - z) + terraces + badlands + plateau + 22 * noise(x * 0.009, z * 0.009, 201)
}

struct HeightField
{
    kind:       Landscape
    elevations: Array!{f32}
}

impl HeightField
{
    func create(kind: Landscape)->HeightField
    {
        var result = HeightField{kind: kind}
        result.elevations.resize(MapSide * MapSide)
        for row in MapSide
        {
            let z = (cast(f32, row) - 1) * SampleMeters
            for column in MapSide
            {
                let x      = (cast(f32, column) - 1) * SampleMeters
                let height = kind == .Alpine ? alpineElevation(x, z) : canyonElevation(x, z)
                result.elevations[row * MapSide + column] = height
            }
        }

        return result
    }

    mtd const elevation(x, z: f32)->f32
    {
        let u  = Math.clamp(x / SampleMeters + 1, 0_f32, cast(f32, MapSide - 1))
        let v  = Math.clamp(z / SampleMeters + 1, 0_f32, cast(f32, MapSide - 1))
        let ix = Math.min(cast(u32, u), MapSide - 2)
        let iz = Math.min(cast(u32, v), MapSide - 2)
        let at = iz * MapSide + ix
        let a  = blend(.elevations[at], .elevations[at + 1], u - ix)
        let b  = blend(.elevations[at + MapSide], .elevations[at + MapSide + 1], u - ix)
        return blend(a, b, v - iz)
    }

    mtd const surface(worldX, worldZ: f64)->TerrainSample
    {
        let x        = cast(f32, worldX - cast(f64, Origin.x) * FinestCellMeters)
        let z        = cast(f32, worldZ - cast(f64, Origin.z) * FinestCellMeters)
        let height   = .elevation(x, z)
        let dx       = (.elevation(x + SampleMeters, z) - .elevation(x - SampleMeters, z)) / (2 * SampleMeters)
        let dz       = (.elevation(x, z + SampleMeters) - .elevation(x, z - SampleMeters)) / (2 * SampleMeters)
        let slope    = Math.sqrt(dx * dx + dz * dz)
        let mottling = noise(x * 0.026, z * 0.026, 211)
        if .kind == .Alpine
        {
            let meadow = Vector3{0.075, 0.142, 0.044} * blend(0.60, 1.35, mottling)
            let stone  = Vector3{0.235, 0.23, 0.20} * blend(0.67, 1.21, mottling)
            let barren = Math.max(ramp(0.55, 1.12, slope), ramp(1050, 1520, height))
            let snow   = ramp(1580, 2270, height + 200 * mottling - 295 * slope + 110 * dz)
            let land   = meadow + (stone - meadow) * barren
            let silt   = Vector3{0.10, 0.16, 0.155}
            let bank   = ramp(48, 155, Math.abs(x - alpineRiver(z)))
            return {height, silt + (land + (Vector3{0.81, 0.85, 0.87} - land) * snow - silt) * bank}
        }

        let layer     = 0.5 + 0.5 * Math.sin(height * 0.068 + 0.9 * noise(x * 0.0017, z * 0.0017, 217))
        let sienna    = Vector3{0.34, 0.111, 0.048}
        let sandstone = Vector3{0.61, 0.353, 0.177}
        let shale     = sienna + (sandstone - sienna) * layer
        let bench     = Vector3{0.37, 0.264, 0.139}
        let rock      = bench + (shale - bench) * ramp(0.19, 0.71, slope)
        return {height, rock * blend(0.80, 1.16, mottling)}
    }
}

func reliefBand(spacing, wavelength: f32)->f32 => 1 - ramp(wavelength * 0.24, wavelength * 0.48, spacing)

// The high bands disappear before they alias. Repeat the same function in the wide and ground cooks.
func landscapeRelief(kind: Landscape, worldX, worldZ, spacing: f64)->f32
{
    let x      = cast(f32, worldX - cast(f64, Origin.x) * FinestCellMeters)
    let z      = cast(f32, worldZ - cast(f64, Origin.z) * FinestCellMeters)
    let grid   = cast(f32, spacing)
    let bank   = Math.abs(x - (kind == .Alpine ? alpineRiver(z) : canyonRiver(z)))
    let relief = blend(0.37, 1, ramp(100, 550, bank))
    var offset = 0_f32
    if let weight = reliefBand(grid, 420) where weight > 0
    {
        offset += 105 * weight * (ridge(x / 420, z / 530, 711) - 0.52)
    }

    if let weight = reliefBand(grid, 95) where weight > 0
    {
        offset += 20 * weight * (detail(x / 95, z / 72, 741) - 0.5)
    }

    if let weight = reliefBand(grid, 18) where weight > 0
    {
        offset += 4.5 * weight * (ridge(x / 18, z / 14, 787) - 0.5)
    }

    if let weight = reliefBand(grid, 2.8) where weight > 0
    {
        offset += 0.62 * weight * (detail(x / 2.8, z / 2.8, 821) - 0.5)
    }

    if let weight = reliefBand(grid, 0.68) where weight > 0
    {
        offset += 0.095 * weight * (noise(x / 0.68, z / 0.68, 853) - 0.5)
    }

    return offset * relief
}
