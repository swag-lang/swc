#global private

using Swag

// Each bounds-checked read of a long chain of tests can fold only after the one before it. The
// optimizer keeps sweeping for as long as the function shrinks, however long the chain is.
#[Swag.NoInline]
func skipSeparators(line: string, from: u64)->u64
{
    var at = from
    while at < line.count and
          (line[at] == '1' or
           line[at] == '-' or
           line[at] == ':' or
           line[at] == 'T' or
           line[at] == 'Z' or
           line[at] == '.' or
           line[at] == ',' or
           line[at] == '+' or
           line[at] == ' ' or
           line[at] == '/' or
           line[at] == '[' or
           line[at] == ']' or
           line[at] == '|' or
           line[at] == '_' or
           line[at] == '=' or
           line[at] == '*' or
           line[at] == '%' or
           line[at] == '&' or
           line[at] == '#' or
           line[at] == '!' or
           line[at] == '?' or
           line[at] == ';' or
           line[at] == '<' or
           line[at] == '>' or
           line[at] == '~')
    {
        at += 1
    }

    if at < line.count and line[at] == 'x'
    {
        at += 1
    }

    while at < line.count and
          (line[at] == '2' or
           line[at] == '-' or
           line[at] == ':' or
           line[at] == 'T' or
           line[at] == 'Z' or
           line[at] == '.' or
           line[at] == ',' or
           line[at] == '+' or
           line[at] == ' ' or
           line[at] == '/' or
           line[at] == '[' or
           line[at] == ']' or
           line[at] == '|' or
           line[at] == '_' or
           line[at] == '=' or
           line[at] == '*' or
           line[at] == '%' or
           line[at] == '&' or
           line[at] == '#' or
           line[at] == '!' or
           line[at] == '?' or
           line[at] == ';' or
           line[at] == '<' or
           line[at] == '>' or
           line[at] == '~')
    {
        at += 1
    }

    if at < line.count and line[at] == 'x'
    {
        at += 1
    }

    while at < line.count and
          (line[at] == '3' or
           line[at] == '-' or
           line[at] == ':' or
           line[at] == 'T' or
           line[at] == 'Z' or
           line[at] == '.' or
           line[at] == ',' or
           line[at] == '+' or
           line[at] == ' ' or
           line[at] == '/' or
           line[at] == '[' or
           line[at] == ']' or
           line[at] == '|' or
           line[at] == '_' or
           line[at] == '=' or
           line[at] == '*' or
           line[at] == '%' or
           line[at] == '&' or
           line[at] == '#' or
           line[at] == '!' or
           line[at] == '?' or
           line[at] == ';' or
           line[at] == '<' or
           line[at] == '>' or
           line[at] == '~')
    {
        at += 1
    }

    return at
}

#test
{
    Swag.require(skipSeparators("", 0) == 0)
    Swag.require(skipSeparators("abc", 0) == 0)
    Swag.require(skipSeparators("1-:TZ.,+ /[]|_=*%&#!?;<>~x2-x3~a", 0) == 31)
}
