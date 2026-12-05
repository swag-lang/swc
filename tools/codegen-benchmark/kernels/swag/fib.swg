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
    Swag.print(fib(42), "\n")
}
