#global #[Swag.StrictSafety]
#global private
using Core

// A private method without a clause says which part of the object its result is: one value of the type, and all of it.

struct Plan
{
    name:   String
    fields: Array!{u32}
}

struct Reader
{
    plan:   Plan
    frames: Array!{u32}
    other:  Plan
}

impl Reader
{
    mtd planOf()->*Plan
    {
        return ref .plan
    }

    mtd eitherOf(flag: bool)->*Plan
    {
        return flag ? ref .plan : ref .other
    }

    mtd begin()
        where ends .frames
    {
        .frames.add(1)
    }

    mtd clearFields()
        where ends .plan.fields
    {
        .plan.fields.clear()
    }

    mtd clearOther()
        where ends .other.fields
    {
        .other.fields.clear()
    }

    mtd readAll()->u32
        where ends .frames
    {
        var sum = 0_u32
        for value in .planOf().fields
        {
            .begin()
            sum += value
        }

        return sum
    }

    mtd readFirst()->u32
        where ends .other.fields
    {
        let first = ref .planOf().fields[0]
        .clearOther()
        return deref first
    }

    mtd readEnded()->u32
        where ends .plan.fields
    {
        let first = ref .planOf().fields[0]
        .clearFields()
        return deref first     // swc-expected-error {{strict_err_ended_view}}
    }

    mtd readEither(flag: bool)->u32
        where ends .other.fields
    {
        let first = ref .eitherOf(flag).fields[0]
        .clearOther()
        return deref first     // swc-expected-error {{strict_err_ended_view}}
    }
}
