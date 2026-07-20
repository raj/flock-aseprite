# Loads a native .aseprite, spawns it as an animated sprite, and plays its "spin" tag.
#
#   crystal run examples/show_ase.cr
#   WGPU_FRAMES=180 crystal run examples/show_ase.cr   # headless smoke
require "../src/flock-aseprite"

app = Flock::App.new
app.add_plugin(Flock::WindowPlugin.new("Flock - Aseprite", 640, 480))
app.add_plugin(Flock::RenderPlugin.new)
app.add_plugin(Flock::Aseprite::AsepritePlugin.new) # advances tags every frame

app.add_startup do |world, _cmd|
  gpu = world.resource(Flock::GpuContext)
  world.add(world.spawn, Flock::Camera2D.new(clear_color: Flock::Color.new(0.10, 0.11, 0.14)))

  clip = Flock::Aseprite.load(gpu, "assets/demo.aseprite")
  # 16px art scaled up 16x, playing the ping-pong "spin" tag.
  Flock::Aseprite.spawn(clip, world, Flock::Vec2.new(0.0, 0.0), tag: "spin", scale: 16.0)
end

app.run
