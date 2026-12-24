func fib(n: s64)->s64
{
    if n < 2
    {
        return n
    }

    return fib(n - 1) + fib(n - 2)
}

#main
{
    // The argument is only known when the program runs, so no compiler can compute the result: it is 42.
    Swag.print(fib(41 + cast(s64, Swag.args().count)), "\n")
}
