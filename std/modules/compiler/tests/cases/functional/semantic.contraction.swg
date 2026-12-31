#global #[Swag.StrictSafety]
#global private

// A product and the sum that uses it are rounded once, by the rules of the source, but for a product
// that something else reads, one whose factor changed since, one from another block, a total that a loop adds to, or
// what a strict function says. Every way to run the program gives the same answers.
#test
{
    const Program = """

        func sum(a, b, c: f64)->f64        => a * b + c
        func right(a, b, c: f64)->f64      => c + a * b
        func opposite(a, b, c: f64)->f64   { let n = -c
            return n - a * b }
        func difference(a, b, c: f64)->f64 { let n = -c
            return a * b - n }
        func products(a, b, c: f64)->f64   { let n = -c
            return a * b - n * 1.0 }

        func turning(a, b, c: f64)->f64
        {
        var result: f64
        let n = -c
        for _ in 2 { result = a * b - n * 1.0 }
        return result
        }

        func named(a, b, c: f64)->f64
        {
        let product = a * b
        let same    = product
        return same + c
        }

        func twice(a, b, c: f64)->f64
        {
        let product = a * b
        let first   = product + c
        return first + (product + c)
        }

        func changed(a, b, c: f64)->f64
        {
        var factor  = a
        let product = factor * b
        factor = c
        let result = product + c
        return factor == 0 ? 1.0 : result
        }

        func later(a, b, c: f64)->f64
        {
        let product = a * b
        if c > 0 { return 1 }
        return product + c
        }

        func total(a, b, c: f64)->f64
        {
        var result = c
        for _ in 1 { result += a * b }
        return result
        }

        func added(a, b, c: f64)->f64
        {
        var result = c
        result += a * b
        return result
        }

        // What a chain of sums gives late is added, when a root, a quotient or the next turn waits for it.
        func early(a, b, c: f64)->f64    => Swag.sqrt(a * b + c)
        func root(a, b, c: f64)->f64     => Swag.sqrt(c * 1.0 + a * b)
        func scaled(a, b, c: f64)->f64   => Swag.sqrt((c * 1.0 + a * b) * 1.0)
        func quotient(a, b, c: f64)->f64 => 1 / (c * 1.0 + a * b)

        func chained(a, b, c: f64)->f64
        {
        var result = c
        for _ in 1 { result = result * 1.0 + a * b }
        return result
        }

        func apart(a, b, c: f64)->f64
        {
        var result = c
        for _ in 1 { result = result + a * b + c * 0.0 }
        return result
        }

        func powers(a, b, c: f64)->f64
        {
        var result = a
        for _ in 1 { result = result * b + c }
        return result
        }

        #[Swag.StrictFloat]
        func strict(a, b, c: f64)->f64 => a * b + c

        func short(a, b, c: f32)->f32 => a * b + c

        var g_X = 1.0_f64 + 1.0 / 134217728.0
        var g_Y = -1.0_f64 - 1.0 / 67108864.0
        var g_Short = 1.0_f32 + 1.0 / 4096.0

        #main
        {
        const X = 1.0_f64 + 1.0 / 134217728.0
        const Y = -1.0_f64 - 1.0 / 67108864.0
        const Early = #run sum(X, X, Y)
        Swag.print(Early == sum(X, X, Y) and Early == sum(g_X, g_X, g_Y), "\\n")
        Swag.print(sum(g_X, g_X, g_Y) != 0, " ", right(g_X, g_X, g_Y) != 0, " ", opposite(g_X, g_X, g_Y) != 0, " ")
        Swag.print(difference(g_X, g_X, g_Y) != 0, " ", named(g_X, g_X, g_Y) != 0, " ", twice(g_X, g_X, g_Y) != 0, " ")
        Swag.print(changed(g_X, g_X, g_Y) != 0, " ", later(g_X, g_X, g_Y) != 0, " ", total(g_X, g_X, g_Y) != 0, " ")
        Swag.print(added(g_X, g_X, g_Y) != 0, " ", strict(g_X, g_X, g_Y) != 0, " ")
        Swag.print(short(g_Short, g_Short, -1.0_f32 - 1.0 / 2048.0) != 0, " ", products(g_X, g_X, g_Y) != 0, " ", turning(g_X, g_X, g_Y) != 0, " ")
        Swag.print(early(g_X, g_X, g_Y) != 0, " ", root(g_X, g_X, g_Y) != 0, " ", scaled(g_X, g_X, g_Y) != 0, " ")
        Swag.print(quotient(g_X, g_X, g_Y) < 1e300, " ", chained(g_X, g_X, g_Y) != 0, " ", apart(g_X, g_X, g_Y) != 0, " ")
        Swag.print(powers(g_X, g_X, g_Y) != 0)
        }

        """

    expectOutput(Program, "true\ntrue true true true true false false false false true false true false true true false true false false true true", {contractsFloats: true})
    expectOutput(Program, "true\nfalse false false false false false false false false false false false false false false false false false false false false")
}

// Vectors follow the same rules, but for the total of a loop. A factor that changes after the product keeps the value
// that the product read, and `Swag.mulAdd` always rounds twice.
#test
{
    const Program = """

        alias Lanes = #simd [4] f32

        func sum(a, b, c: Lanes)->Lanes        => a * b + c
        func right(a, b, c: Lanes)->Lanes      => c + a * b
        func opposite(a, b, c: Lanes)->Lanes   { let n = Swag.vecSplat(0.0_f32) - c
            return n - a * b }
        func difference(a, b, c: Lanes)->Lanes { let n = Swag.vecSplat(0.0_f32) - c
            return a * b - n }
        func products(a, b, c: Lanes)->Lanes   => c * Swag.vecSplat(1.0_f32) + a * b

        func changed(a, b, c: Lanes)->Lanes
        {
        var first   = a
        var second  = b
        let product = first * second
        first  = c
        second = c
        let result = product + c
        return first[0] == second[3] ? result : c
        }

        func twice(a, b, c: Lanes)->Lanes
        {
        let product = a * b
        let first   = product + c
        return first + (product + c)
        }

        func total(a, b, c: Lanes)->Lanes
        {
        var result = c
        for _ in 1 { result += a * b }
        return result
        }

        func marked(a, b, c: Lanes)->Lanes => Swag.mulAdd(a, b, c)

        #[Swag.StrictFloat]
        func strict(a, b, c: Lanes)->Lanes => a * b + c

        func show(value: Lanes) { Swag.print(value[0] != 0 and value[3] == value[0], " ") }

        var g_X = 1.0_f32 + 1.0 / 4096.0
        var g_Y = -1.0_f32 - 1.0 / 2048.0

        #main
        {
        let x = Swag.vecSplat(g_X)
        let y = Swag.vecSplat(g_Y)
        show(sum(x, x, y))
        show(right(x, x, y))
        show(opposite(x, x, y))
        show(difference(x, x, y))
        show(products(x, x, y))
        show(changed(x, x, y))
        show(twice(x, x, y))
        show(total(x, x, y))
        show(marked(x, x, y))
        show(strict(x, x, y))
        }

        """

    expectOutput(Program, "true true true true true true false true false false ", {contractsFloats: true})
    expectOutput(Program, "false false false false false false false false false false ")
}
