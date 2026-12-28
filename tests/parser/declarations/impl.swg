#global private

impl A for B { }
impl A.B for B { }
impl A.B for B.X { }
impl A.B { }
impl A { }

impl I for A
{
    mtd impl toto() {}
}

impl GenericSample
{
    mtd pairWith!{U}(other: U)->U => other
    mtd makeTriple!{U, V}(other: U, tail: V)->V => tail
    mtd pickPair!{Left: s32, Right: s32}()->s32 => Left + Right
    mtd makeIndexedTriple!{U, V, Left: s32, Right: s32}(other: U, tail: V)->s32 => Left + Right
    mtd tagged!{U, N: s32}(other: U)->s32 => N
}
