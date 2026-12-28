#global private

using Core, Pixel

// Every specimen in one surface, each filled with what a host reads of a file cheaply.
struct FileTileSpecimenProbe
{
    using wnd: Wnd
}

impl IWnd for FileTileSpecimenProbe
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        const Keywords = ["func", "let", "using"]
        let notes = [FileTile.SpecimenNote{0.0, 0.15, 60}, FileTile.SpecimenNote{0.17, 0.08, 64}, FileTile.SpecimenNote{0.27, 0.1, 67},
                     FileTile.SpecimenNote{0.4, 0.3, 72}, FileTile.SpecimenNote{0.0, 0.4, 48}, FileTile.SpecimenNote{0.45, 0.5, 55},
                     FileTile.SpecimenNote{0.72, 0.12, 71}, FileTile.SpecimenNote{0.86, 0.14, 69}]
        for index in 22
        {
            let rect    = Math.Rectangle{16 + cast(f32, index % 6) * 196, 16 + cast(f32, index / 6) * 186, 180, 135}
            var content = FileTile.Content{name: "file", facts: "kind", detail: "1 KB"}
            let spec    = ref content.specimen
            switch index
            {
            case 0:  with spec { .kind = .Picture
                .aspect = 4.0 / 3
                .datum = "4032 x 3024" }
            case 1:  with spec { .kind = .Film
                .aspect = 2.39
                .datum = "1:42:10 · 1920 x 804" }
            case 2:  with spec { .kind = .Sound
                .title = "Clair de lune"
                .byline = "Claude Debussy"
                .aside = "Suite bergamasque"
                .seconds = 252
                .datum = "4:12" }
            case 3:  with spec { .kind = .Score
                .notes = notes
                .datum = "3 tracks · 2:31" }
            case 4:  with spec { .kind = .Model
                .datum = "1.24 M triangles" }
            case 5:  with spec { .kind = .Typeface
                .text = "Rag 0123 &?" }
            case 6:  with spec { .kind = .Pages
                .title = "Annual report 2025"
                .count = 86
                .aspect = 0.707
                .datum = "86 p." }
            case 7:  with spec { .kind = .Document
                .title = "Service agreement"
                .datum = "3,412 words" }
            case 8:  with spec { .kind = .Book
                .title = "The Red and the Black"
                .byline = "Stendhal" }
            case 9:  with spec { .kind = .Comic
                .count = 48
                .datum = "48 pages" }
            case 10: with spec { .kind = .Sheet
                .text = "Sales\nCosts\nSummary" }
            case 11: with spec { .kind = .Table
                .text = "date\tclient\tamount\n03-01\tNorth\t1,240.00\n03-02\tGlass\t86.50\n03-04\tNorth\t78.20"
                .datum = "1,204 rows" }
            case 12: with spec { .kind = .Slides
                .title = "Roadmap Q1"
                .count = 24
                .datum = "24 slides" }
            case 13: with spec { .kind = .Drawing
                .datum = "2 pages" }
            case 14: with spec { .kind = .Code
                .text = "using Core\n\nfunc main()\n{\n    let n = 42\n    Console.print(n)\n}"
                .keywords = Keywords }
            case 15: with spec { .kind = .Markdown
                .text = "# Install\nThe tool needs a compiler and a shell.\n\n## Steps\n- Fetch the sources\n- Build them\n" }
            case 16: with spec { .kind = .Web
                .title = "Swag - Home"
                .byline = "One language, one tool" }
            case 17: with spec { .kind = .Notebook
                .datum = "18 cells" }
            case 18: with spec { .kind = .Captions
                .text = "- Are you coming tonight?\n- I don't know yet."
                .byline = "00:01:12,400"
                .datum = "412 cues" }
            case 19: with spec { .kind = .Archive
                .text = "docs/\nsrc/\nREADME.md\nbuild.swgs\nLICENSE"
                .datum = "+ 119 more" }
            case 20: with spec { .kind = .Bytes
                .text = "0000 7F 45 4C 46 02 01 01 00\n0008 00 00 00 00 00 00 00 00\n0010 03 00 3E 00 01 00 00 00"
                .marked = 16
                .datum = "ELF 64-bit" }
            case 21: with spec { .kind = .Model
                .datum = "1.24 M triangles"
                .remark = "too large"
                .faded = true }
            }

            FileTile.paint(me, evt.paintContext.painter, rect, ref content, FileTile.Options{showCaption: false})
        }
    }
}

// Each kind keeps its shape in Papier; the Encre tiles are covered by the file tile golden.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(1188, 762)
    host.theme.setLight()
    let probe = Wnd.create!{FileTileSpecimenProbe}(ref host.root)
    probe.dockStyle = .Center
    host.root.applyLayout()
    var image = host.render(ref host.root)
    Pixel.Testing.assertImageGolden(ref image, "filetilespecimen.paper")
}
