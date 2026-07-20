require "./ase"
require "./sheet"
require "../../../../flock/src/flock/gpu"

module Flock
  module Aseprite
    # A loaded, ready-to-play Aseprite asset: the atlas texture plus the frame regions and tags.
    # Build one with `Aseprite.load` (native .aseprite) or `Aseprite.load_sheet` (JSON+PNG), share
    # it across as many entities as you like, and `release` it when done.
    class AsepriteClip
      getter texture : Texture
      getter width : Int32
      getter height : Int32
      getter frames : Array(Frame)
      getter tags : Hash(String, Tag)

      def initialize(@texture : Texture, doc : Document)
        @width = doc.width
        @height = doc.height
        @frames = doc.frames
        @atlas_w = doc.atlas_width.to_f32
        @atlas_h = doc.atlas_height.to_f32
        @tags = {} of String => Tag
        doc.tags.each { |t| @tags[t.name] = t }
      end

      # UV rect (uv_min, uv_size) of frame `i` within the atlas texture.
      def uv(i : Int32) : {Vec2, Vec2}
        f = @frames[i]
        {Vec2.new(f.x / @atlas_w, f.y / @atlas_h), Vec2.new(f.w / @atlas_w, f.h / @atlas_h)}
      end

      def tag(name : String) : Tag?
        @tags[name]?
      end

      def frame_count : Int32
        @frames.size
      end

      def release : Nil
        @texture.release
      end
    end

    # Per-entity animation state: which clip, the active frame range (a tag or the whole clip),
    # and playback cursor. Advanced each frame by `AsepritePlugin`, which drives the entity's
    # Sprite UVs. Switch tags at runtime with `anim.value = anim.value.with_tag("jump")`.
    struct AsepriteAnimation
      include Component
      property clip : AsepriteClip
      property from : Int32
      property to : Int32
      property direction : LoopDir
      property index : Int32
      property timer : Float32  # ms accumulated on the current frame
      property speed : Float32  # playback rate multiplier
      property playing : Bool
      property forward : Bool   # ping-pong: current sweep direction
      property repeat : Int32   # 0 = loop forever
      property loops : Int32    # completed loops (for `repeat`)

      def initialize(@clip, @from, @to, @direction = LoopDir::Forward, @index = 0,
                     @timer = 0.0f32, @speed = 1.0f32, @playing = true,
                     @forward = true, @repeat = 0, @loops = 0)
      end

      # Returns a copy positioned on `name`'s range/direction (unchanged if the tag is unknown).
      def with_tag(name : String) : AsepriteAnimation
        a = self
        if t = @clip.tag(name)
          a.from = t.from; a.to = t.to; a.direction = t.direction; a.repeat = t.repeat
          a.index = t.from; a.timer = 0.0f32; a.forward = true; a.loops = 0; a.playing = true
        end
        a
      end
    end

    # Loads a native `.aseprite`/`.ase` file: composites the frames and uploads them as one
    # Nearest-filtered atlas texture (crisp pixel art).
    def self.load(gpu : GpuContext, path : String) : AsepriteClip
      doc = parse_file(path)
      tex = Texture.from_pixels(gpu, doc.atlas_width, doc.atlas_height, doc.atlas_pixels.not_nil!,
        filter: SamplerFilter::Nearest, mipmaps: false)
      AsepriteClip.new(tex, doc)
    end

    # Loads an Aseprite JSON export + its PNG atlas (Nearest, no mipmaps).
    def self.load_sheet(gpu : GpuContext, json_path : String) : AsepriteClip
      doc = parse_sheet_file(json_path)
      img = doc.image_path || raise "Aseprite sheet #{json_path} has no \"image\" in its meta"
      tex = Texture.load(gpu, img, filter: SamplerFilter::Nearest, mipmaps: false)
      AsepriteClip.new(tex, doc)
    end

    # Spawns an animated sprite entity: Transform2D + Sprite (on the clip's atlas) + an
    # AsepriteAnimation cursor. Pass `tag:` to start on a named animation.
    def self.spawn(clip : AsepriteClip, world : World, position : Vec2 = Vec2.new, *,
                   tag : String? = nil, scale : Number = 1.0, z : Number = 0.0,
                   playing : Bool = true) : Entity
      from = 0
      to = clip.frame_count - 1
      dir = LoopDir::Forward
      repeat = 0
      if tag && (t = clip.tag(tag))
        from = t.from; to = t.to; dir = t.direction; repeat = t.repeat
      end
      uv_min, uv_size = clip.uv(from)
      e = world.spawn
      world.add(e, Transform2D.new(position: position, scale: Vec2.new(scale.to_f32, scale.to_f32)))
      world.add(e, Sprite.new(Vec2.new(clip.width.to_f32, clip.height.to_f32), Color::WHITE,
        texture: clip.texture, z: z.to_f32, uv_min: uv_min, uv_size: uv_size))
      world.add(e, AsepriteAnimation.new(clip, from, to, dir, from, playing: playing, repeat: repeat))
      e
    end

    # Advances one frame within [from, to], honoring the loop direction and `repeat`.
    protected def self.advance(a : AsepriteAnimation) : AsepriteAnimation
      return a if a.from == a.to # single-frame animation
      case a.direction
      when .forward?
        a.index >= a.to ? (a.index = a.from; a = on_loop(a)) : (a.index += 1)
      when .reverse?
        a.index <= a.from ? (a.index = a.to; a = on_loop(a)) : (a.index -= 1)
      else # ping-pong (either start direction)
        if a.forward
          a.index >= a.to ? (a.forward = false; a.index -= 1) : (a.index += 1)
        else
          a.index <= a.from ? (a.forward = true; a.index += 1; a = on_loop(a)) : (a.index -= 1)
        end
      end
      a
    end

    protected def self.on_loop(a : AsepriteAnimation) : AsepriteAnimation
      return a if a.repeat == 0
      a.loops += 1
      a.playing = false if a.loops >= a.repeat
      a
    end

    # Registers the per-frame animation system (Update): advances every AsepriteAnimation by the
    # frame's delta time and writes the current frame's UVs into its Sprite.
    class AsepritePlugin < Plugin
      def build(app : App) : Nil
        app.add_system(Schedule::Update) do |world, _cmd|
          dt = world.resource(Flock::Time).delta.to_f32 * 1000.0f32
          world.query(AsepriteAnimation, Sprite) do |_e, ap, sp|
            a = ap.value
            next unless a.playing
            a.timer += dt * a.speed
            guard = 0
            while a.playing && a.timer >= frame_ms(a) && (guard += 1) < 4096
              a.timer -= frame_ms(a)
              a = Aseprite.advance(a)
            end
            ap.value = a
            uv_min, uv_size = a.clip.uv(a.index)
            s = sp.value
            s.uv_min = uv_min
            s.uv_size = uv_size
            s.texture = a.clip.texture
            sp.value = s
          end
        end
      end

      private def frame_ms(a : AsepriteAnimation) : Float32
        d = a.clip.frames[a.index].duration_ms
        d <= 0 ? 1.0f32 : d.to_f32
      end
    end
  end
end
