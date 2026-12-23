// Swag keeps expanded functions beside one liners.
#test
{
    const Source = """func empty()->bool => false

                      func contains(offset, count, size: u64)->bool
                      {
                          return offset <= size and count <= size - offset
                      }
                      """

    requireUnchanged(Source, "style = swag")
}

// Swag keeps expanded methods beside one liners.
#test
{
    const Source = """impl Buffer
                      {
                          mtd count()->u64 => .size

                          mtd clear()
                          {
                              .storage.release()
                          }
                      }
                      """

    requireUnchanged(Source, "style = swag")
}

// Swag keeps enum paragraphs.
#test
{
    const Source = """enum Filter
                      {
                          Blur
                          Soften


                          Sobel
                          Laplacian
                      }
                      """

    const Expected = """enum Filter
                        {
                            Blur
                            Soften

                            Sobel
                            Laplacian
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Swag intrinsic calls stay stable.
#test
{
    const Source = """func contextSaysJit()->bool
                      {
                          return Swag.getContext().runtimeFlags & .FromCompiler ? true : false
                      }

                      func jitCallMatchesContext()->bool
                      {
                          return Swag.jit() == contextSaysJit()
                      }

                      #test
                      {
                          var context = Swag.getContext()
                          #assert(#defined(context.panic))
                          Swag.assert(#defined(context.panic))

                          Swag.setContext(context)
                          Swag.assert(Swag.getContext() == ref context)
                      }
                      """

    requireUnchanged(Source, "style = swag")
}

// Swag keeps access modifiers with their declarations.
#test
{
    const Source = """#global public

                      private
                      func hidden() {}

                      struct Record
                      {
                          public readonly
                          count: s32

                          private
                          {
                              cached: bool
                          }
                      }
                      """

    const Expected = """#global public

                        private func hidden() {}

                        struct Record
                        {
                            public readonly count: s32

                            private
                            {
                                cached: bool
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Swag separates access blocks.
#test
{
    const Source = """struct Record
                      {
                          public
                          {
                              first: s32
                          }
                          cached: bool
                          public
                          {
                              value: s32
                              readonly
                              {
                                  count: s32
                              }
                          }
                      }
                      """

    const Expected = """struct Record
                        {
                            public
                            {
                                first: s32
                            }

                            cached: bool

                            public
                            {
                                value: s32

                                readonly
                                {
                                    count: s32
                                }
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// A closure given as a named literal field opens its body under the field
// that names it, exactly like an unnamed closure argument does.
#test
{
    const Source = """func run()
                      {
                          target({
                              first: func(x: s32)
                          {
                              work(x)
                              work(x)
                          },
                              second: 1})
                      }
                      """

    const Expected = """func run()
                        {
                            target({
                                first: func(x: s32)
                                {
                                    work(x)
                                    work(x)
                                },
                                second: 1})
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Has everything that the repository style changes.
const Mangled = """struct   Point {
                     x:s32
                           y  :  s32
                   }
                   func  add( a:s32,b:s32 )->s32 {
                        return a+b ;
                   }
                   """

// Without any option, the text stays as it is.
#test
{
    requireUnchanged(Mangled, "")
    requireUnchanged(Mangled, "style = preserve")
}

// The default options are the repository style.
#test
{
    const Expected = """struct Point
                        {
                            x: s32
                            y: s32
                        }

                        func add(a: s32, b: s32)->s32
                        {
                            return a + b
                        }
                        """
    requireFormat(Mangled, Expected, "style = swag")

    let options   = Formatting.Options{}
    let file      = SourceFile.fromText("a.swg", Mangled)
    var formatter: Formatting.Formatter
    Swag.require((formatter.format(ref file, ref options) orelse "") == Expected)
}

// Modifiers join their declaration in the order of the author.
#test
{
    const Joined = "var first: s32\n\n// The declaration starts before either modifier.\n% % var value: s32\n\nnamespace Nested\n{\n    var first: s32\n\n    // Keep the same order inside a namespace.\n    % % var value: s32\n}\n"
    const Split  = "var first: s32\n\n// The declaration starts before either modifier.\n%\n% var value: s32\n\nnamespace Nested\n{\n    var first: s32\n\n    // Keep the same order inside a namespace.\n    %\n% var value: s32\n}\n"
    for storage in ["late", "tls", "global"]
    {
        for access in ["private", "public", "internal"]
        {
            for isStorageFirst in [false, true]
            {
                let first    = isStorageFirst ? storage : access
                let second   = isStorageFirst ? access : storage
                let expected = Format.toString(Joined, first, second, first, second)
                let split    = Format.toString(Split, first, second, first, second)
                requireFormat(expected, expected, "style = swag")
                requireFormat(split, expected, "style = swag")
            }
        }
    }
}

// The repository style keeps the line endings and the width of the lines.
#test
{
    let options = Formatting.Options{}
    Swag.require(options.endOfLineStyle == .Preserve and options.columnLimit == 0)
    requireUnchanged("func foo()\r\n{\r\n    return\r\n}\r\n", "style = swag")
}

// A text with an error gives nothing, and the formatter still works after it.
#test
{
    let options   = Formatting.Options{}
    let broken    = SourceFile.fromText("a.swg", "func (\n")
    let valid     = SourceFile.fromText("b.swg", "const  A=1\n")
    var formatter: Formatting.Formatter
    Swag.require(formatter.format(ref broken, ref options) == null)
    Swag.require(formatter.unit.diagnostics.hasErrors())
    Swag.require((formatter.format(ref valid, ref options) orelse "") == "const A = 1\n")
    Swag.require(not formatter.unit.diagnostics.hasErrors())
}
