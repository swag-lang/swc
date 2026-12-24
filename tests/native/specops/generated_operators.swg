#global private

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedPair
{
    x, y: s32
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedOuter
{
    pair: GeneratedPair
    tag:  s32
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedGenericBox!{T}
{
    value: T
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedGenericPair!{T}
{
    left, right: T
}

#[Swag.Operators(opEquals)]
struct GeneratedEqualsIgnoresUserCompare
{
    value: s32
}

impl GeneratedEqualsIgnoresUserCompare
{
    mtd const opCompare(_: GeneratedEqualsIgnoresUserCompare)->s32
    {
        return 0
    }
}

#[Swag.Operators(opCompare)]
struct GeneratedCompareOnly
{
    value: s32
}

struct EqualityOnlyField
{
    value: s32
}

impl EqualityOnlyField
{
    mtd const opEquals(other: EqualityOnlyField)->bool
    {
        return .value == other.value
    }
}

#[Swag.Operators(opEquals)]
struct GeneratedEqualityOnlyField
{
    field: EqualityOnlyField
}

struct NonComparableField
{
    value: s32
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedIgnoredField
{
    key: s32
    #[Swag.OperatorIgnore]
    cache: NonComparableField
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedGenericIgnoredField!{T}
{
    key: T
    #[Swag.OperatorIgnore]
    cache: NonComparableField
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedOnlyIgnoredFields
{
    #[Swag.OperatorIgnore]
    cache: NonComparableField
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedEmpty {}

#test
{
    let a = GeneratedPair{x: 1, y: 2}
    let b = GeneratedPair{x: 1, y: 2}
    let c = GeneratedPair{x: 1, y: 3}

    Swag.require(a == b)
    Swag.require(a != c)
    Swag.require((a <=> c) < 0)
    Swag.require(c > a)
}

#test
{
    let a = GeneratedOuter{pair: GeneratedPair{x: 1, y: 2}, tag: 10}
    let b = GeneratedOuter{pair: GeneratedPair{x: 1, y: 2}, tag: 10}
    let c = GeneratedOuter{pair: GeneratedPair{x: 1, y: 2}, tag: 11}

    Swag.require(a == b)
    Swag.require(a < c)
}

#test
{
    let a = GeneratedGenericBox!{s32}{value: 3}
    let b = GeneratedGenericBox!{s32}{value: 3}
    let c = GeneratedGenericBox!{s32}{value: 4}

    Swag.require(a == b)
    Swag.require(a != c)
    Swag.require(a < c)
}

#test
{
    let a = GeneratedGenericBox!{GeneratedPair}{value: GeneratedPair{x: 1, y: 2}}
    let b = GeneratedGenericBox!{GeneratedPair}{value: GeneratedPair{x: 1, y: 2}}
    let c = GeneratedGenericBox!{GeneratedPair}{value: GeneratedPair{x: 2, y: 1}}

    Swag.require(a == b)
    Swag.require(a < c)
}

#test
{
    let a = GeneratedGenericPair!{s32}{left: 1, right: 2}
    let b = GeneratedGenericPair!{s32}{left: 1, right: 2}
    let c = GeneratedGenericPair!{s32}{left: 1, right: 3}

    Swag.require(a == b)
    Swag.require(a < c)
}

#test
{
    let a = GeneratedEqualsIgnoresUserCompare{value: 7}
    let b = GeneratedEqualsIgnoresUserCompare{value: 7}
    let c = GeneratedEqualsIgnoresUserCompare{value: 9}

    Swag.require(a == b)
    Swag.require(a != c)
}

#test
{
    let a = GeneratedCompareOnly{value: 1}
    let b = GeneratedCompareOnly{value: 2}

    Swag.require(a < b)
    Swag.require((b <=> a) > 0)
}

#test
{
    let a = GeneratedEqualityOnlyField{field: EqualityOnlyField{value: 4}}
    let b = GeneratedEqualityOnlyField{field: EqualityOnlyField{value: 4}}
    let c = GeneratedEqualityOnlyField{field: EqualityOnlyField{value: 5}}

    Swag.require(a == b)
    Swag.require(a != c)
}

#test
{
    let a = GeneratedIgnoredField{key: 1, cache: NonComparableField{value: 10}}
    let b = GeneratedIgnoredField{key: 1, cache: NonComparableField{value: 20}}
    let c = GeneratedIgnoredField{key: 2, cache: NonComparableField{value: 10}}

    Swag.require(a == b)
    Swag.require((a <=> b) == 0)
    Swag.require(a < c)
}

#test
{
    let a = GeneratedGenericIgnoredField!{s32}{key: 1, cache: NonComparableField{value: 10}}
    let b = GeneratedGenericIgnoredField!{s32}{key: 1, cache: NonComparableField{value: 20}}
    let c = GeneratedGenericIgnoredField!{s32}{key: 2, cache: NonComparableField{value: 10}}

    Swag.require(a == b)
    Swag.require((a <=> b) == 0)
    Swag.require(a < c)
}

#test
{
    let a = GeneratedOnlyIgnoredFields{cache: NonComparableField{value: 10}}
    let b = GeneratedOnlyIgnoredFields{cache: NonComparableField{value: 20}}

    Swag.require(a == b)
    Swag.require((a <=> b) == 0)
}

#test
{
    let a = GeneratedEmpty{}
    let b = GeneratedEmpty{}

    Swag.require(a == b)
    Swag.require((a <=> b) == 0)
}
