# flock-aseprite — load Aseprite assets into the Flock engine.
#
#   require "flock-aseprite"
#
#   clip = Flock::Aseprite.load(gpu, "assets/hero.aseprite")   # native .aseprite/.ase
#   clip = Flock::Aseprite.load_sheet(gpu, "assets/hero.json")  # or the JSON+PNG export
#   Flock::Aseprite.spawn(clip, world, Flock::Vec2.new(0, 0), tag: "walk")
#   app.add_plugin(Flock::Aseprite::AsepritePlugin.new)         # plays the tags each frame
#
# The parsers (`Flock::Aseprite.parse`/`parse_sheet`) are pure Crystal and run headless via
# `require "flock/aseprite/ase"`; this entry point also pulls in the render layer, which needs
# the native GPU/window stack (the sibling Flock shard, relative path).
require "./flock/aseprite/ase"
require "./flock/aseprite/sheet"
require "./flock/aseprite/render"
