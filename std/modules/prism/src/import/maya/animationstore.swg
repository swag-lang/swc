#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

const TransformCurveCount = 9_u32

enum MotionSlot: u32
{
    TranslateX
    TranslateY
    TranslateZ
    RotateX
    RotateY
    RotateZ
    ScaleX
    ScaleY
    ScaleZ
    Visibility
    FocalLength
    NearPlane
    FarPlane
    LightIntensity
    LightExposure
    LightColorR
    LightColorG
    LightColorB
    ConeAngle
    PenumbraAngle
    ApertureHorizontal
    ApertureVertical
    OrthoWidth
    FilmOffsetX
    FilmOffsetY
    Count
}

struct AnimationStore
{
    secondsPerUnit: f64 = 1.0 / 24
    items:          Array!{MayaCurve}
    private names:  HashTable!{string, u32}
}

impl AnimationStore
{
    mtd setTimeUnit(unit: string)
    {
        switch unit
        {
        case "hour", "hours":
            .secondsPerUnit = 3600

        case "min", "minute":
            .secondsPerUnit = 60

        case "sec", "second":
            .secondsPerUnit = 1

        case "millisec":
            .secondsPerUnit = 0.001

        case "game":
            .secondsPerUnit = 1.0 / 15

        case "film":
            .secondsPerUnit = 1.0 / 24

        case "pal":
            .secondsPerUnit = 1.0 / 25

        case "ntsc":
            .secondsPerUnit = 1.0 / 30

        case "show":
            .secondsPerUnit = 1.0 / 48

        case "palf":
            .secondsPerUnit = 1.0 / 50

        case "ntscf":
            .secondsPerUnit = 1.0 / 60

        case "29.97df":
            .secondsPerUnit = 1001.0 / 30000

        default:
            if Utf8.endsWith(unit, "fps")
            {
                let rate = catch StrConv.toF64(unit[until unit.count - 3]) orelse 0_f64
                if rate > 0 and Math.isFinite(rate)
                {
                    .secondsPerUnit = 1 / rate
                }
            }
        }
    }

    mtd add(kind: CurveKind, name: string)->u32 fail
        where .names keeps name
        where ends .items
    {
        if name.count == 0 or .names.contains(name)
        {
            fail invalidError("Maya animation node has an empty or duplicate name '%'", name)
        }

        if .items.count >= Missing
        {
            fail limitError("Maya exceeds the limit of % animation nodes", Missing)
        }

        let id = cast(u32, .items.count)
        discard .names.add(name, id)
        .items.add({kind: kind})
        return id
    }

    mtd const find(name: string)->u32
        => .names.getOrDefault(name.count != 0 and name[0] == ':' ? name[1 until] : name, Missing)

    mtd readAscii(index: u32, name: string, reader: *Reader) fail
        => try .items[index].readAscii(name, reader)

    mtd readBinary(index: u32, chunk: BinaryChunk) fail
        => try .items[index].readBinary(chunk)

    mtd const publish(document: *Document, scene: *Scene, output: [..] const u32, zUp: bool, maxNodes: u64) fail
    {
        var baker = AnimationBaker{store: me, document: document, scene: scene, zUp: zUp, maxNodes: maxNodes}
        try baker.build(output)
    }
}
