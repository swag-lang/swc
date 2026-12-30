#global private

using Core

// One source and the tree that a browser makes of it.
//
// An element stands between brackets, with its attributes before a colon and its content after it. A text stands between
// apostrophes.
struct SourceTree
{
    source: string
    tree:   string
}

// Writes the tree below a node.
func writeTree(output: *String, document: *const HtmlDocument, parent: u32)
{
    for child in document.children(parent)
    {
        if document.constNode(child).kind == .Text
        {
            output.append(Format.toString("'%'", document.textOf(child)))
            continue
        }

        output.append(Format.toString("(%", document.name(child)))
        for attribute in document.attributes(child)
        {
            output.append(Format.toString(" %=%", document.text(attribute.name), document.text(attribute.value)))
        }

        output.append(":")
        writeTree(output, document, child)
        output.append(")")
    }
}

// Checks the trees of whole sources, then those of the same sources read byte after byte.
func checkTrees(cases: [..] const SourceTree, loc = #callerlocation)
{
    for sample in cases
    {
        for byByte in 2
        {
            var document = HtmlDocument.create()
            var parser: HtmlParser
            parser.start(ref document)
            let step = byByte ? 1_u64 : sample.source.count
            var at   = 0_u64
            while at < sample.source.count
            {
                parser.feed(sample.source[at until at + step])
                at += step
            }

            parser.finish()
            var tree: String
            writeTree(ref tree, ref document, 0)
            Swag.require(tree == sample.tree, Format.toString("%: %", sample.source, tree), loc)
        }
    }
}

// Formatting that a block cuts goes on inside it and after it, and a link never holds another.
#test
{
    checkTrees([
        SourceTree{"<!DOCTYPE html><b>one<p>two</b>three</p>",
                   "(html:(head:)(body:(b:'one')(p:(b:'two')'three')))"},
        SourceTree{"<!DOCTYPE html><i><h2>a</i>b</h2>c",
                   "(html:(head:)(body:(i:)(h2:(i:'a')'b')'c'))"},
        SourceTree{"<!DOCTYPE html><b><i>x</b>y</i>z",
                   "(html:(head:)(body:(b:(i:'x'))(i:'y')'z'))"},
        SourceTree{"<!DOCTYPE html><p><b class=\"k\" id=u>a<p>b</b>c",
                   "(html:(head:)(body:(p:(b class=k id=u:'a'))(p:(b class=k id=u:'b')'c')))"},
        SourceTree{"<!DOCTYPE html><a href=1>x<div>y<a href=2>z</a></div>",
                   "(html:(head:)(body:(a href=1:'x')(div:(a href=1:'y')(a href=2:'z'))))"},
        SourceTree{"<!DOCTYPE html><u><u><u><u>a</u></u></u></u>",
                   "(html:(head:)(body:(u:(u:(u:(u:'a'))))))"},
        SourceTree{"<!DOCTYPE html><nobr>a<nobr>b",
                   "(html:(head:)(body:(nobr:'a')(nobr:'b')))"},
        SourceTree{"<!DOCTYPE html><font size=2><center>a</font>b</center>",
                   "(html:(head:)(body:(font size=2:)(center:(font size=2:'a')'b')))"},
        SourceTree{"<!DOCTYPE html><b><b><b><b><p>x",
                   "(html:(head:)(body:(b:(b:(b:(b:(p:'x')))))))"}])
}

// An end tag that is left out is where the next element puts it.
#test
{
    checkTrees([
        SourceTree{"<!DOCTYPE html><ul><li>a<li>b<ul><li>c</ul><li>d</ul>",
                   "(html:(head:)(body:(ul:(li:'a')(li:'b'(ul:(li:'c')))(li:'d'))))"},
        SourceTree{"<!DOCTYPE html><dl><dt>a<dd>b<dt>c</dl>",
                   "(html:(head:)(body:(dl:(dt:'a')(dd:'b')(dt:'c'))))"},
        SourceTree{"<!DOCTYPE html><li><div><li>a",
                   "(html:(head:)(body:(li:(div:))(li:'a')))"},
        SourceTree{"<!DOCTYPE html><p>a<ul><li>b</ul>c",
                   "(html:(head:)(body:(p:'a')(ul:(li:'b'))'c'))"},
        SourceTree{"<!DOCTYPE html><p>a<table><tr><td>b</table>",
                   "(html:(head:)(body:(p:'a')(table:(tbody:(tr:(td:'b'))))))"},
        SourceTree{"<!DOCTYPE html><h1>a<h2>b</h1>c",
                   "(html:(head:)(body:(h1:'a')(h2:'b')'c'))"},
        SourceTree{"<!DOCTYPE html><button>a<button>b",
                   "(html:(head:)(body:(button:'a')(button:'b')))"},
        SourceTree{"<!DOCTYPE html><ruby>a<rt>b<rp>c</ruby>",
                   "(html:(head:)(body:(ruby:'a'(rt:'b')(rp:'c'))))"},
        SourceTree{"<!DOCTYPE html><select><option>a<option>b<optgroup><option>c</select>d",
                   "(html:(head:)(body:(select:(option:'a')(option:'b')(optgroup:(option:'c')))'d'))"},
        SourceTree{"<!DOCTYPE html><select>a<input>b",
                   "(html:(head:)(body:(select:'a')(input:)'b'))"},
        SourceTree{"<!DOCTYPE html><option>a<option>b",
                   "(html:(head:)(body:(option:'a')(option:'b')))"},
        SourceTree{"<!DOCTYPE html><div>a</p>b</div></br>",
                   "(html:(head:)(body:(div:'a'(p:)'b')(br:)))"}])
}

// A table has its rows and its groups of rows even when the source leaves them out, and what it does not accept goes in front of it.
#test
{
    checkTrees([
        SourceTree{"<!DOCTYPE html><table><td>a<td>b<tr><th>c</table>",
                   "(html:(head:)(body:(table:(tbody:(tr:(td:'a')(td:'b'))(tr:(th:'c'))))))"},
        SourceTree{"<!DOCTYPE html><table><col><caption>a</table>",
                   "(html:(head:)(body:(table:(colgroup:(col:))(caption:'a'))))"},
        SourceTree{"<!DOCTYPE html><table>a<tr>b<td>c</table>d",
                   "(html:(head:)(body:'ab'(table:(tbody:(tr:(td:'c'))))'d'))"},
        SourceTree{"<!DOCTYPE html><table> <tr> <td>a</td> </tr> </table>",
                   "(html:(head:)(body:(table:' '(tbody:(tr:' '(td:'a')' ')' '))))"},
        SourceTree{"<!DOCTYPE html><table><b><tr><td>a</b>b</table>c",
                   "(html:(head:)(body:(b:)(table:(tbody:(tr:(td:'ab'))))(b:'c')))"},
        SourceTree{"<!DOCTYPE html><table><div>a<tr><td>b</div>c</table>",
                   "(html:(head:)(body:(div:'a')(table:(tbody:(tr:(td:'bc'))))))"},
        SourceTree{"<!DOCTYPE html><table><tr><td>a<table><td>b</table>c</table>",
                   "(html:(head:)(body:(table:(tbody:(tr:(td:'a'(table:(tbody:(tr:(td:'b'))))'c'))))))"},
        SourceTree{"<!DOCTYPE html><table><td>a</tbody>b<tfoot><td>c</table>",
                   "(html:(head:)(body:'b'(table:(tbody:(tr:(td:'a')))(tfoot:(tr:(td:'c'))))))"},
        SourceTree{"<!DOCTYPE html><table><input type=hidden><input><form><td>a</form>b</table>",
                   "(html:(head:)(body:(input:)(table:(input type=hidden:)(form:)(tbody:(tr:(td:'ab'))))))"},
        SourceTree{"<!DOCTYPE html><tr><td>a</td></tr>",
                   "(html:(head:)(body:'a'))"},
        SourceTree{"<!DOCTYPE html><table><td><p>a</table></p>b",
                   "(html:(head:)(body:(table:(tbody:(tr:(td:(p:'a')))))(p:)'b'))"}])
}

// The parts of a document exist whatever its source holds.
#test
{
    checkTrees([
        SourceTree{"<!DOCTYPE html>a",
                   "(html:(head:)(body:'a'))"},
        SourceTree{"<!DOCTYPE html><title>T</title><p>a",
                   "(html:(head:(title:'T'))(body:(p:'a')))"},
        SourceTree{"<!DOCTYPE html><link rel=x><body class=c>a<body class=d id=i>b",
                   "(html:(head:(link rel=x:))(body class=c id=i:'ab'))"},
        SourceTree{"<!DOCTYPE html></head><meta name=a><p>b",
                   "(html:(head:(meta name=a:))(body:(p:'b')))"},
        SourceTree{"<!DOCTYPE html><style>p</style>a<style>q</style>",
                   "(html:(head:(style:'p'))(body:'a'(style:'q')))"},
        SourceTree{"<!DOCTYPE html><noscript><link rel=x><p>a</noscript>b",
                   "(html:(head:(noscript:(link rel=x:)))(body:(p:'ab')))"},
        SourceTree{"<!DOCTYPE html>a</body>b</html>c",
                   "(html:(head:)(body:'abc'))"},
        SourceTree{"<!DOCTYPE html><html lang=a>x<html lang=b dir=ltr>",
                   "(html lang=a dir=ltr:(head:)(body:'x'))"},
        SourceTree{"<!DOCTYPE html><template><p>a</template>b",
                   "(html:(head:(template:(p:'a')))(body:'b'))"}])
}

// A drawing and a formula keep their elements until one of the page ends them.
#test
{
    checkTrees([
        SourceTree{"<!DOCTYPE html><svg><title>a<b>c</title><path/><g/>d</svg>e",
                   "(html:(head:)(body:(svg:(title:'a'(b:'c'(path:(g:'de')))))))"},
        SourceTree{"<!DOCTYPE html><svg><g><p>a</svg>b",
                   "(html:(head:)(body:(svg:(g:))(p:'ab')))"},
        SourceTree{"<!DOCTYPE html><svg><![CDATA[a<b]]></svg>",
                   "(html:(head:)(body:(svg:'a<b')))"},
        SourceTree{"<!DOCTYPE html><math><mi>a<b>c</mi><mspace/>d</math>e",
                   "(html:(head:)(body:(math:(mi:'a'(b:'c'(mspace:'de'))))))"},
        SourceTree{"<!DOCTYPE html><svg><a><font>x<font color=red>y",
                   "(html:(head:)(body:(svg:(a:(font:'x')))(font color=red:'y')))"}])
}

// A bracket, a sign or a number that starts nothing is text, and a comment ends where a browser ends it.
#test
{
    checkTrees([
        SourceTree{"<!DOCTYPE html>a<3 b</ c>d</>e< f",
                   "(html:(head:)(body:'a<3 bde< f'))"},
        SourceTree{"<!DOCTYPE html><!-->a<!--->b<!--c--!>d<!-- e -- f -->g",
                   "(html:(head:)(body:'abdg'))"},
        SourceTree{"<!DOCTYPE html><?php echo 1 ?>a<!x>b",
                   "(html:(head:)(body:'ab'))"},
        SourceTree{"<!DOCTYPE html>a&#65b&#x42;&#0;&#x110000;&#128;&#;&#x;",
                   "(html:(head:)(body:'aAbB��€&#;&#x;'))"},
        SourceTree{"<!DOCTYPE html><title>a&amp;b&lt</title><textarea>\n&gt;<b></textarea>",
                   "(html:(head:(title:'a&b<'))(body:(textarea:'><b>')))"},
        SourceTree{"<!DOCTYPE html><p a=\"1\" A=2 b=c/>d",
                   "(html:(head:)(body:(p a=1 b=c/:'d')))"},
        SourceTree{"<!DOCTYPE html><p class=a class=b>",
                   "(html:(head:)(body:(p class=a:)))"},
        SourceTree{"<!DOCTYPE html><xmp><b></xmp><plaintext></plaintext>a",
                   "(html:(head:)(body:(xmp:'<b>')(plaintext:'</plaintext>a')))"},
        SourceTree{"<!DOCTYPE html><p><b>a<plaintext>b</b>",
                   "(html:(head:)(body:(p:(b:'a'))(plaintext:(b:'b</b>'))))"},
        SourceTree{"<!DOCTYPE html>a&b&copy=c&notit;&amp",
                   "(html:(head:)(body:'a&b©=c¬it;&'))"}])
}
