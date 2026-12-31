// `path` differs for every call, so that no call can reuse the result of another one.
func fib(n: s64, path: u64)->s64
{
    if n < 2
    {
        return n + cast(s64, (path >> 7) & 1)
    }

    return fib(n - 1, path * #wrap 31 + #wrap 1) + fib(n - 2, path * #wrap 31 + #wrap 2)
}

#main
{
    // The argument is only known when the program runs, so no compiler can compute the result: it is 42.
    Swag.print(fib(41 + cast(s64, Swag.args().count), 0), "\n")
}
