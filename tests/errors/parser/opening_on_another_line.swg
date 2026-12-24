#global private

// An error in a list that starts on another line says which list, and shows where it starts.
func arguments()
{
    first(1,
          2 3)                // swc-expected-error {{expected ',' in this argument list before '3'}}
    first(1,
          impl)               // swc-expected-error {{keyword 'impl' does not belong in this argument list}}
    Swag.assert(true
                false)        // swc-expected-error {{expected ',' in this argument list}}
}

func genericArguments()
{
    let first = Map!{s32,
                     if}()             // swc-expected-error {{keyword 'if' does not belong in this generic argument list}}
    let second = Map!{s32,
                      s32 string}()     // swc-expected-error {{expected ',' in this generic argument list before 'string'}}
}

func arrays()
{
    let numbers = [1,
                   2 3]     // swc-expected-error {{expected ',' in this array literal before '3'}}
    let point = Point{1,
                      if}     // swc-expected-error {{keyword 'if' does not belong in this initializer list}}
}

#[Swag.Inline,
  Swag.NoInline Swag.Pure]     // swc-expected-error {{expected ',' in this attribute list before 'Swag'}}
func attributes() {}

#[Swag.Inline,
  5]     // swc-expected-error {{expected an identifier in this attribute list}}
func attributeName() {}

func parameters(first: s32,
                5: s32) {}     // swc-expected-error {{expected an identifier in this parameter list before '5'}}

func genericParameters!{T,
                        5}() {}     // swc-expected-error {{expected an identifier in this generic parameter list before '5'}}

alias Callback = func(s32,
                      5)     // swc-expected-error {{expected a type in this parameter list}}

func captures()
{
    let run = func|first,
                   5|() {}     // swc-expected-error {{expected an identifier in this capture list}}
}

// The line shows a list that starts on it.
func sameLine()
{
    first(1, 2 3)     // swc-expected-error {{expected ',' before '3'}}
}

// Other delimiters are nearer than the list.
func nested()
{
    first(1,
          (2 +))     // swc-expected-error {{symbol ')' does not belong here}}
}

// What stops the reading of a list tells which one was left open.
func unclosed()
{
    first(          // swc-expected-error {{parser_err_expected_closing}}
          1
    let x = 3     // swc-expected-error {{expected ',' in this argument list before 'let'}}
}
