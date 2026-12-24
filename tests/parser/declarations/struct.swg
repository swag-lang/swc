#global private

struct A {}
struct A
{
}

struct FormLine
{
    #[Serialization.NoSerialize]
    {
    }
}

// Generic parameters
struct A!{T} { }
struct A!{A, B} { }
struct A!{A, B, C} { }
struct A!{A, B : s32, C} { }
struct A!{A, B : s32 = 0, C} { }
struct A!{A, B : s32 = 0, C = bool} { }
struct A!{A, B: s32} { }
struct A!{A = s32, B: s32 = 0} { }
struct A!{A = [..] s32, B: s32 = 0} { }

struct A!{T} where T == s32 { }
struct A!{T, N: s32 = 4} where N > 0 { }
union U!{T} { a: T }
interface I!{T} { mtd ok() }
