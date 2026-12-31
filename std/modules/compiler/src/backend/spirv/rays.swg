#global #[Swag.StrictSafety]
#global internal

// Follows rays through a scene, each one in a variable of the shader.
struct SpirvRays
{
    private
    {
        #[Swag.View]
        words: maybe *SpirvWords
    }
}

// What a hit gives, with its type. A truth value has the type `Void`.
private struct HitPart
{
    call: IrDeviceCall
    op:   SpvOp
    type: IrType
}

private const HitParts = [
    HitPart{.HitDistance, .RayHitDistance, .F32},
    {.HitCustomIndex, .RayHitCustomIndex, .I32},
    {.HitInstance, .RayHitInstance, .I32},
    {.HitTableOffset, .RayHitTableOffset, .I32},
    {.HitGeometry, .RayHitGeometry, .I32},
    {.HitPrimitive, .RayHitPrimitive, .I32},
    {.HitWeights, .RayHitWeights, .F32x2},
    {.HitIsFrontFacing, .RayHitFrontFace, .Void},
    {.HitObjectOrigin, .RayHitObjectOrigin, .F32x3},
    {.HitObjectDirection, .RayHitObjectDirection, .F32x3}]

impl SpirvRays
{
    // Starts a shader.
    mtd start(words: *SpirvWords)
        where .words keeps words
    {
        .words = words
    }

    // Prepares the ray in the variable `ray`. `given` has the scene, the flags, the mask, the origin, the nearest distance,
    // the direction and the farthest distance.
    mtd begin(ray: u32, given: [..] const u32)
        where ends .words.code
    {
        let words = unwrap .words
        let scene = words.compute(.ConvertToScene, words.typeOf(.TypeScene), [given[0]])
        words.emit(.RayInitialize, [ray, scene, given[1], given[2], given[3], given[4], given[5], given[6]])
    }

    // Moves the ray in the variable `ray`, and returns a truth value for the call that gives one.
    mtd move(call: IrDeviceCall, ray, distance: u32)->u32
        where ends .words.code
    {
        let words = unwrap .words
        switch call
        {
        case .RayNext:      return words.compute(.RayProceed, words.boolType(), [ray])
        case .RayAccept:    words.emit(.RayConfirmIntersection, [ray])
        case .RayAcceptBox: words.emit(.RayGenerateIntersection, [ray, distance])
        default:            words.emit(.RayTerminate, [ray])
        }

        return 0
    }

    // Returns what is known of a hit: the candidate when `hit` is zero, and the committed one when it is one.
    mtd read(call: IrDeviceCall, ray, hit: u32, types: *SpirvMemory)->u32
        where ends .words.code
        where ends types.failure
    {
        let words = unwrap .words
        let which = words.uint(hit)
        if call == .HitKind
        {
            // A candidate has no number for nothing, so the others come one earlier.
            let kind = words.compute(.RayHitType, words.uintType(), [ray, which])
            return hit != 0 ? kind : words.compute(.IAdd, words.uintType(), [kind, words.uint(1)])
        }

        for part in HitParts where part.call == call
        {
            return words.compute(part.op, part.type == .Void ? words.boolType() : types.typeOfIr(part.type), [ray, which])
        }

        unreachable
    }
}
