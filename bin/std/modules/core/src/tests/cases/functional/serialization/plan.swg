#global if #command == Swag.CompilerCommand.Test
#global private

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
    #[DisplayCategory("Presentation")]
    #[Serialization.Key("wire-value")]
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
    var errorOutcome: Swag.Error
    catch buildSerializationPlan(EmptyPlanKey) into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error is Errors.SerializationError)
    Swag.require(Errors.message(error) == "serialized field needs a non-empty key")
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
