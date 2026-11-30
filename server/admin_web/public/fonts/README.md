# Admin panel web fonts

All woff2 files are Latin subsets built with fontTools (`pip install fonttools brotli`).
Subset ranges (UNICODES below): Basic Latin, Latin-1, General Punctuation, currency (euro), arrows, minus.

| File | What | Source zip |
|---|---|---|
| `montserrat-var.woff2` | Montserrat variable, upright only, wght 100-900, keeps all layout features (tnum, kern, liga) | `Montserrat.zip` (`Montserrat-VariableFont_wght.ttf`) |
| `benzin-semibold.woff2` | Benzin Semibold | `font.zip` (`Benzin-Semibold.ttf`) |
| `benzin-bold.woff2` | Benzin Bold | `font.zip` (`Benzin-Bold.ttf`) |
| `benzin-extrabold.woff2` | Benzin ExtraBold | `font.zip` (`Benzin-ExtraBold.ttf`) |
| `Montserrat-OFL.txt` | SIL Open Font License for Montserrat | `Montserrat.zip` (`OFL.txt`) |

## Command

```bash
UNICODES='U+0000-00FF,U+0131,U+0152-0153,U+02BB-02BC,U+02C6,U+02DA,U+02DC,U+2000-206F,U+2074,U+20AC,U+2122,U+2190-2199,U+2212,U+2215'
pyftsubset SRC.ttf --unicodes="$UNICODES" --flavor=woff2 --layout-features='*' --output-file=OUT.woff2
```

## Licensing

Benzin: the supplied archive has no license file; the owner must confirm the license allows self-hosting it in this panel.
