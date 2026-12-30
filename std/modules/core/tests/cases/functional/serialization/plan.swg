#global #[Swag.StrictSafety]
#global private

using Core.Math

struct DuplicatePlanKeys
{
    #[Serialization.Key("shared")]
    first: s32

    #[Serialization.Key("shared")]
    second: s32
}

struct EmptyPlanKey
{
    #[Serialization.Key("")]
    value: s32
}

#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr DisplayCategory(name: string)

struct PlanLookupProbe
{
    #[DisplayCategory("Presentation"),
        Serialization.Key("wire-value")]
    value: s32

    #[DisplayCategory("Presentation")]
    plain: s32
}

func buildSerializationPlan(type: typeinfo) fail
{
    let structType = assume cast(*const Swag.TypeInfoStruct, type)
    discard try Serialization.planFor(structType)
}

func lookupProbePlan()->*const Serialization.Plan fail
{
    let structType = assume cast(*const Swag.TypeInfoStruct, PlanLookupProbe)
    return try Serialization.planFor(structType)
}

// The captured error keeps both source field names and their conflicting wire key.
#test
{
    var errorOutcome: Swag.Error
    catch buildSerializationPlan(DuplicatePlanKeys) into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error is Errors.SerializationError)
    let message = Errors.message(error)
    Swag.require(Utf8.contains(message, unwrap #typeof(DuplicatePlanKeys).fullname))
    Swag.require(Utf8.endsWith(message, "fields [[first]] and [[second]] use key [[shared]]"))
}

#test
{
    requireError(try buildSerializationPlan(EmptyPlanKey), Errors.SerializationError, "serialized field needs a non-empty key")
}

#test
{
    let plan = expect lookupProbePlan()
    Swag.require(plan.fields.count == 2)

    let field = plan.fieldByKey("wire-value")
    Swag.require(field != null and field.key == "wire-value")
    Swag.require(plan.fieldByKey("plain") != null and plan.fieldByKey("Presentation") == null)
    Swag.require(plan.fieldByKey("missing") == null)
}

struct ScratchPlanAllocator
{
    calls: u32
}

impl Swag.IAllocator for ScratchPlanAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .calls += 1
        (unwrap Swag.getContext().defaultAllocator).alloc(request)
    }

    mtd impl realloc(request: *Swag.AllocatorRequest)
    {
        .calls += 1
        (unwrap Swag.getContext().defaultAllocator).realloc(request)
    }

    mtd impl free(request: *Swag.AllocatorRequest)
        where ends request.address
    {
        (unwrap Swag.getContext().defaultAllocator).free(request)
    }
}

#[Serialization.TagBinTypeId("51010203-0405-0607-0809-0a0b0c0d0e0f")]
struct FirstUsedInScratch
{
    #[Serialization.TagBinFieldId(1)]
    value: s32

    #[Serialization.TagBinFieldId(2)]
    name: String
}

// The plans of a type live as long as the process, and not in the allocator that its first use happens to have.
#test
{
    var scratch:   ScratchPlanAllocator
    let type = assume cast(*const Swag.TypeInfoStruct, FirstUsedInScratch)
    var allocator: Swag.IAllocator
    #[Swag.Trusted("The allocator is a local of this test, which outlives the block that uses it")]
    {
        allocator = ref scratch
    }

    Memory.withAllocator(allocator)
    {
        discard expect Serialization.planFor(type)
        discard expect Serialization.tagBinPlanFor(type)
        discard expect Serialization.TagBin.fastPlanFor(type)
        discard Curve.shared(.EaseInBack)
        discard Reflection.typeFromName("Core.String")
    }

    Swag.require(scratch.calls == 0)
}

#[Serialization.TagBinTypeId("52010203-0405-0607-0809-0a0b0c0d0e0f")]
struct EndsWithAPlan
{
    #[Serialization.TagBinFieldId(1)]
    value: s32 = 3
}

impl EndsWithAPlan
{
    mtd opDrop() { discard catch Serialization.TagBin.fastPlanFor(assume cast(*const Swag.TypeInfoStruct, FirstUsedInScratch)) }
    mtd opPostCopy() {}
}

#[Serialization.TagBinTypeId("53010203-0405-0607-0809-0a0b0c0d0e0f")]
struct HoldsSuchValues
{
    #[Serialization.TagBinFieldId(1)]
    values: Array!{EndsWithAPlan}
}

// The plan of a type looks at a default value, whose end can ask for another plan.
#test
{
    let type = assume cast(*const Swag.TypeInfoStruct, HoldsSuchValues)
    let plan = expect Serialization.TagBin.fastPlanFor(type)
    Swag.require(plan != null and plan.fields.count == 1)
}
