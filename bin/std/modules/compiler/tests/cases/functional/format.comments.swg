// Space after line comment prefix.
#test
{
    const Source = """//hello
                      // already fine
                      //----
                      const X = 1 //trailing
                      """

    const Expected = """// hello
                        // already fine
                        //----
                        const X = 1 // trailing
                        """

    requireFormat(Source, Expected, "space-after-line-comment-prefix = true")
}

// Normalize section separators.
#test
{
    const Source = """// ----
                      const X = 1
                      """

    const Expected = """// -----------------
                        const X = 1
                        """

    const Style = """normalize-section-separators = true
                     section-separator-width = 20
                     """
    requireFormat(Source, Expected, Style)
}

// Reflow paragraph.
#test
{
    const Source = """// aaa bbb ccc ddd
                      // eee
                      const X = 1
                      """

    const Expected = """// aaa bbb ccc
                        // ddd eee
                        const X = 1
                        """

    const Style = """comment-reflow = reflow
                     column-limit = 16
                     """
    requireFormat(Source, Expected, Style)
}

// Reflow joins short lines.
#test
{
    const Source = """// aaa
                      // bbb
                      // ccc
                      const X = 1
                      """

    const Expected = """// aaa bbb ccc
                        const X = 1
                        """

    const Style = """comment-reflow = reflow
                     column-limit = 40
                     """
    requireFormat(Source, Expected, Style)
}

// Normalize mode.
#test
{
    const Source = """//one
                      //two words
                      const X = 1
                      """

    const Expected = """// one
                        // two words
                        const X = 1
                        """

    requireFormat(Source, Expected, "comment-reflow = normalize")
}

// Last in block keeps block indent.
#test
{
    const Source = """func f()
                      {
                          var x = 1
                          discard x
                      // last
                      }
                      """

    const Expected = """func f()
                        {
                            var x = 1
                            discard x
                            // last
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Last in nested block keeps block indent.
#test
{
    const Source = """func f(v: s32)
                      {
                          if v == 1
                          {
                              discard v
                          // inner last
                          }
                      // outer last
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            if v == 1
                            {
                                discard v
                                // inner last
                            }
                            // outer last
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Last in switch keeps arm indent.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case 0:
                              discard v
                          case 1:
                              discard v
                          // end of the last arm
                          }
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            switch v
                            {
                            case 0:
                                discard v
                            case 1:
                                discard v
                                // end of the last arm
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     indent-case-labels = false
                     indent-case-blocks = true
                     """
    requireFormat(Source, Expected, Style)
}

// Before case label keeps label indent.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case 0:
                              discard v

                              // introduces the next arm
                          case 1:
                              discard v
                          }
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            switch v
                            {
                            case 0:
                                discard v

                            // introduces the next arm
                            case 1:
                                discard v
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     indent-case-labels = false
                     indent-case-blocks = true
                     """
    requireFormat(Source, Expected, Style)
}

// Inside a bracket settle in one pass.
#test
{
    const Source = """const T: [8] u8 = [
                            1, 2,
                           // second row
                             3, 4,
                         // third row
                           5, 6,
                          7, 8]
                      """

    const Expected = """const T: [8] u8 = [
                              1, 2,
                               // second row
                               3, 4,
                             // third row
                             5, 6,
                            7, 8]
                        """

    requireFormat(Source, Expected, "style = swag")
}

// The lines that a reflow adds take the line ending of the style.
#test
{
    requireFormat("// one two three four\r\n// five six seven eight nine ten\r\nconst A = 1\r\n",
                  "// one two three\n// four five six\n// seven eight nine\n// ten\nconst A = 1\n",
                  "comment-reflow = reflow\ncolumn-limit = 20\nend-of-line-style = lf")
}
