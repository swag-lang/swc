// Sort ascending.
#test
{
    const Source = """using Zeta
                      using Alpha
                      using Beta.Sub
                      const X = 1
                      """

    const Expected = """using Alpha
                        using Beta.Sub
                        using Zeta
                        const X = 1
                        """

    requireFormat(Source, Expected, "sort-using-statements = ascending")
}

// Sort case insensitive.
#test
{
    const Source = """using beta
                      using Alpha
                      const X = 1
                      """

    const Expected = """using Alpha
                        using beta
                        const X = 1
                        """

    requireFormat(Source, Expected, "sort-using-statements = ascending-ci")
}

// Blank line splits runs.
#test
{
    const Source = """using Zeta

                      using Alpha
                      const X = 1
                      """

    requireUnchanged(Source, "sort-using-statements = ascending")
}

// Merge.
#test
{
    const Source = """using Alpha
                      using Beta
                      const X = 1
                      """

    const Expected = """using Alpha, Beta
                        const X = 1
                        """

    requireFormat(Source, Expected, "merge-using-statements = true")
}

// Sort and merge.
#test
{
    const Source = """using Zeta
                      using Alpha
                      const X = 1
                      """

    const Expected = """using Alpha, Zeta
                        const X = 1
                        """

    const Style = """sort-using-statements = ascending
                     merge-using-statements = true
                     """
    requireFormat(Source, Expected, Style)
}
