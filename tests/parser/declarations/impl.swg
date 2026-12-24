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
    func pairWith!{U}(me, other: U)->U => other
    func makeTriple!{U, V}(me, other: U, tail: V)->V => tail
    func pickPair!{Left: s32, Right: s32}(me)->s32 => Left + Right
    func makeIndexedTriple!{U, V, Left: s32, Right: s32}(me, other: U, tail: V)->s32 => Left + Right
    mtd tagged!{U, N: s32}(other: U)->s32 => N
}
