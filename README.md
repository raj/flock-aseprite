# flock-aseprite

[![build](https://img.shields.io/github/actions/workflow/status/raj/flock-aseprite/ci.yml?branch=main&label=build)](https://github.com/raj/flock-aseprite/actions/workflows/ci.yml)
[![tests](https://img.shields.io/github/actions/workflow/status/raj/flock-aseprite/ci.yml?branch=main&label=tests)](https://github.com/raj/flock-aseprite/actions/workflows/ci.yml)
[![coverage](https://coveralls.io/repos/github/raj/flock-aseprite/badge.svg?branch=main)](https://coveralls.io/github/raj/flock-aseprite?branch=main)
[![version](https://img.shields.io/github/v/tag/raj/flock-aseprite?label=version&color=blue)](https://github.com/raj/flock-aseprite/tags)
[![license](https://img.shields.io/github/license/raj/flock-aseprite?color=blue)](LICENSE)

Load [Aseprite](https://www.aseprite.org/) pixel-art assets into the
[Flock](../flock) ECS engine — both the **native `.aseprite`/`.ase`** binary and the
**JSON + PNG sprite-sheet export**.

## What it does

- **Native `.aseprite` parser** (pure Crystal): reads the binary format and composites every
  frame on the CPU — layers, raw and zlib-compressed cels, RGBA / grayscale / indexed color,
  linked cels, per-layer and per-cel opacity (Normal blend, src-over), the palette, animation
  **tags** (loop direction + repeat) and **slices** (pivot + 9-slice). Frames are packed into one
  atlas: a single row, or several when they exceed 8192 px.
- **JSON export parser** (pure Crystal): reads `File ▸ Export Sprite Sheet ▸ JSON Data` (Array or
  Hash layout) — frame regions, durations, `frameTags`, slices — pointing at the exported PNG.
- **Animation layer** (Flock): an `AsepriteAnimation` component + `AsepritePlugin` play tags each
  frame (forward / reverse / ping-pong, finite `repeat` — a ping-pong counts each direction, as in
  Aseprite) by driving a `Sprite`'s atlas UVs.

The parsers are headless (no GPU); only the render layer pulls in Flock's GPU stack.

## Prerequisites

Crystal `>= 1.16`. The parsers are headless; the render layer needs Flock's native stack — see the
[Flock prerequisites](../flock#prerequisites-macos--metal) (`brew install sdl3 sdl3_image sdl3_ttf`,
`wgpu-native` via `../wgpu-cr`). `SDL3_image` decodes the JSON export's PNG. Run `shards install`
first: it fetches Flock into `lib/`.

## Usage

```crystal
require "flock-aseprite"

app.add_plugin(Flock::Aseprite::AsepritePlugin.new) # advances animations each frame

app.add_startup do |world, _cmd|
  gpu = world.resource(Flock::GpuContext)

  clip = Flock::Aseprite.load(gpu, "assets/hero.aseprite")     # native binary
  # clip = Flock::Aseprite.load_sheet(gpu, "assets/hero.json") # or the JSON+PNG export

  Flock::Aseprite.spawn(clip, world, Flock::Vec2.new(0, 0), tag: "walk", scale: 4.0)
end
```

Switch tags at runtime:

```crystal
world.query(Flock::Aseprite::AsepriteAnimation) do |_e, anim|
  anim.value = anim.value.with_tag("jump")
end
```

Read Aseprite data headless (tooling, tests) — no GPU:

```crystal
require "flock/aseprite/ase"   # or "flock/aseprite/sheet"
doc = Flock::Aseprite.parse_file("hero.aseprite")
doc.frame_count            # => 8
doc.tag("walk")            # => Tag(from: 0, to: 3, direction: Forward, ...)
doc.slice("hitbox").keys   # => [SliceKey(x,y,w,h, pivot, 9-slice center), ...]
doc.atlas_pixels           # RGBA8 atlas of every composited frame (see doc.frames)
```

## Limitations

- **JSON export: use Trim disabled.** Trimmed frames pack to their non-empty bounds, so the atlas
  rect no longer matches the canvas the sprite quad is sized to; the render layer does **not**
  reposition trimmed frames (it warns on load). Export with Trim off for correct placement. The
  native `.aseprite` path is unaffected.
- **Per-cel z-index is unsupported.** The native parser skips the cel's 2 z-index bytes and
  composites cels strictly in layer order. Sprites that rely on per-cel z-index to reorder cels
  within a frame will composite in a different order than Aseprite shows.
- Blend modes other than **Normal** are treated as Normal (covers most pixel art).
- **Group-layer visibility** is not propagated to children (individual layer visibility is honored).
- **Tilemap layers** (cel type 3) are skipped.
- One palette per file: if an **indexed** sprite changes its palette between frames, the last one is
  used throughout.
- **Trusted input:** the JSON export's `image` path is used as is (absolute or `../` included). Only
  load sheets you trust.

## Run & test

```sh
crystal spec                       # headless parser tests (.ase binary + JSON export)
crystal run examples/show_ase.cr   # windowed animation demo
```

## License

MIT — see [LICENSE](LICENSE).
