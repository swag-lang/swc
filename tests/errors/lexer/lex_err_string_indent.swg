#global private

// swc-expected-error@(+3) {{lex_err_string_indent}}
const A = """
    abc
  def
    """
