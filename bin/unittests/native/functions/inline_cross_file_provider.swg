namespace InlineCrossFile
{
    #[Swag.Inline]
    func forEachMutable!{T}(values: [..] T, action: func||(*T))
    {
        for i in values.count
        {
            action(ref values[i])
        }
    }

    struct Text
    {
        data:  maybe [*] const u8
        count: u64
    }

    impl Text
    {
        #[Swag.Implicit, Swag.Inline]
        mtd const opCast()->string => Swag.makeString(.data, .count)
    }

    struct TextTarget { count: u64 }

    impl TextTarget
    {
        #[Swag.Inline]
        mtd opSet(value: string) => .set(value)

        #[Swag.NoInline]
        mtd set(value: maybe string) { .count = value.count }
    }

    struct Factory {}
    struct Position { x: s32 }

    impl Factory
    {
        #[Swag.Inline]
        func create!{T}(value: s32 = 0, id: s32 = 0, hook: s32 = 0)->s32
        {
            return create!{T}(value, "", {}, id, hook)
        }

        #[Swag.Inline]
        func create!{T}(value: s32, position: Position, id: s32 = 0, hook: s32 = 0)->s32
        {
            return create!{T}(value, "", position, id, hook)
        }

        func create!{T}(value: s32, name: maybe string, position: Position, id: s32 = 0, hook: s32 = 0)->s32
        {
            return value + 3
        }
    }

    struct Buffer!{T}
    {
        data: [*] T
    }

    impl Buffer
    {
        #[Swag.Inline]
        mtd opIndexAssign!{op: Swag.Operator}(index: u64, value: T)
        {
            let buffer = unwrap .data
            #ast("buffer[index] ", op.symbol(), " value")
        }

        #[Swag.Inline]
        mtd opIndexPtr(index: u64)->*T
        {
            let buffer = unwrap .data
            return buffer + index
        }
    }

    struct Pair { x, y: s32 }

    impl Pair
    {
        // An element type whose compound operator is itself an inlined operator: the generated
        // 'buffer[index] += value' of 'Buffer.opIndexAssign' becomes a nested expansion, and the
        // clone of its receiver pins the symbols the generated identifiers resolved to.
        #[Swag.Inline]
        mtd opAssign!{op: Swag.Operator}(other: Pair)
            where op == .AddAssign
        {
            .x += other.x
            .y += other.y
        }
    }

    #[Swag.NoInline]
    private func increment(value: s32)->s32 => value + 1

    #[Swag.Inline]
    func nested(value: s32)->s32 => increment(value) * 2

    #[Swag.Inline]
    func identity!{T}(value: T)->T => value

    private func apply(value: s32, callback: func(s32)->s32)->s32 => callback(value)

    #[Swag.Inline]
    func withCallback(value: s32)->s32 => apply(value, func(x) => x * 3)

    struct Vector!{T}
    {
        x, y: T
    }

    impl Vector
    {
        #[Swag.Inline]
        mtd const opBinary!{op: Swag.Operator}(other: Vector!{T})->Vector!{T}
            where op == .Add or op == .Sub
        {
            #static if op == .Add
            {
                return InlineCrossFile.Vector!{T}{.x + other.x, .y + other.y}
            }
            else
            {
                return InlineCrossFile.Vector!{T}{.x - other.x, .y - other.y}
            }
        }
    }
}
