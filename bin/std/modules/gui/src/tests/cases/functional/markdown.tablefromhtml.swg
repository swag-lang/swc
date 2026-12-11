#global if #command == Swag.CompilerCommand.Test
#global private

using Core

#test
{
    const Input = """
        <div><style scoped>td { color: red; }</style>
        <table border="1"><thead><tr><th></th><th>Header</th></tr></thead>
        <tbody><tr><th>1</th><td> data &vert; A &amp; B<br> café </td></tr></tbody></table></div>
        """
    let table = Markdown.tableFromHtml(Input)
    Swag.require(table == "|  | Header |\n| --- | --- |\n| 1 | data &#124; A &#38; B café |\n", table)

    Swag.require(Markdown.tableFromHtml("<table><tr><th colspan='2'>Merged</th></tr></table>").isEmpty())
    Swag.require(Markdown.tableFromHtml("<table><tr><th>A</th></tr></table><table><tr><th>B</th></tr></table>").isEmpty())
    Swag.require(Markdown.tableFromHtml("<table><tr><th>Header</th></tr><tr><td><img src='other'></td></tr></table>").isEmpty())
    Swag.require(Markdown.tableFromHtml("<table><tr><td>No header</td></tr></table>").isEmpty())
}
