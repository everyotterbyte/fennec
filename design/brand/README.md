# Ruby

Fennec's mascot: a fennec fox in a sand coat with pink ear insides.

- `ruby-seated.svg`, `ruby-bust.svg`: Ruby as clean vector parts (body, ears,
  head, eyes). `ruby-bust-parts.svg` shows the bust's parts apart.
- `ruby-rig.json`: the palette, pivots and eye outlines the app animates with.
- `source/`: the artwork the vectors are traced from (seated, listening) and
  five state poses not drawn in the app yet.
- `vectorize.py`: redraws the SVGs and the rig from `source/`.
- `title-light.png`, `title-dark.png`: the README's title, "Fennec" in SF Pro
  Display Bold in the accent colour with the seated Ruby in front of the F.
  `title.html` lays it out and `title.sh` redraws both with Chrome.

The app carries its own copy in `fennec-mac/Sources/Fennec/Resources/Ruby/`
(the rig as `ruby-v3-rig.json`); copy the files there after `vectorize.py`
runs. The app icon is the seated Ruby.
