# Debug drawing font

`robotomono-ascii.ttf` is Roboto Mono Regular reduced to the printable ASCII characters (U+0020 to
U+007E), without hinting, layout tables or glyph names, for the text of `Prism.DebugDraw`. It is
made from the Roboto Mono static font bundled in `std/modules/gui/src/theme/`, which comes from
commit 895ec691990d041dd727c7b5afa3ce56525d98e6 of https://github.com/googlefonts/RobotoMono, with
fontTools:

```
pyftsubset robotomono-regular.ttf --unicodes="U+0020-007E" --layout-features='' --no-hinting
  --desubroutinize --no-glyph-names --name-IDs='0,1,2,3,4,5,6'
  --drop-tables+=GSUB,GPOS,GDEF,DSIG,STAT,gasp,prep,fpgm,cvt --output-file=robotomono-ascii.ttf
```

The font is distributed under the SIL Open Font License 1.1 in `ROBOTO-MONO-OFL.txt`; it declares
no reserved font name.
