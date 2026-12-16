require "./ase"
require "./sheet"
require "./anim"
require "flock/gpu"

module Flock
  module Aseprite
    # A loaded, ready-to-play Aseprite asset: the atlas texture plus the frame regions, per-frame
    # durations and tags. Build one with `Aseprite.load` (native .aseprite) or `Aseprite.load_sheet`
    # (JSON+PNG), share it across as many entities as you like, and `release` it when done.
    class AsepriteClip
      getter texture : Texture
      getter width : Int32
      getter height : Int32
      getter frames : Array(Frame)
      getter durations : Array(Int32)
      getter tags : Hash(String, Tag)

      def initialize(@texture : Texture, doc : Document)
        @width = doc.width
        @height = doc.height
        @frames = doc.frames
        @durations = doc.frames.map(&.duration_ms)
        # Fall back to the texture's real size when the source lacks it (e.g. a JSON export with
        # no meta.size) so `uv` never divides by zero and emits NaN.
        @atlas_w = (doc.atlas_width > 0 ? doc.atlas_width : @texture.width.to_i).to_f32
        @atlas_h = (doc.atlas_height > 0 ? doc.atlas_height : @texture.height.to_i).to_f32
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

    # Per-entity animation: which clip + a playback Cursor. Advanced each frame by `AsepritePlugin`,
    # which drives the entity's Sprite UVs. Switch tags at runtime with
    # `anim.value = anim.value.with_tag("jump")`.
    struct AsepriteAnimation
      include Component
      property clip : AsepriteClip
      property cursor : Cursor

      def initialize(@clip, @cursor)
      end

      def playing? : Bool
        @cursor.playing
      end

      def index : Int32
        @cursor.index
      end

      # Returns a copy positioned at the start of `name`'s range (unchanged if the tag is unknown).
      def with_tag(name : String) : AsepriteAnimation
        a = self
        if t = @clip.tag(name)
          a.cursor = Cursor.start(t.from, t.to, t.direction, t.repeat, a.cursor.speed)
        end
        a
      end
    end

    # Loads a native `.aseprite`/`.ase` file: composites the frames and uploads them as one
    # Nearest-filtered atlas texture (crisp pixel art).
    def self.load(gpu : GpuContext, path : String) : AsepriteClip
      doc = parse_file(path)
      if doc.atlas_width > MAX_ATLAS_SIZE || doc.atlas_height > MAX_ATLAS_SIZE
        raise "#{path}: the #{doc.frame_count} frames of #{doc.width}x#{doc.height} don't fit in a " \
              "#{MAX_ATLAS_SIZE}x#{MAX_ATLAS_SIZE} texture"
      end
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
      cursor = Cursor.start(from, to, dir, repeat, playing: playing)
      uv_min, uv_size = clip.uv(cursor.index)
      e = world.spawn
      world.add(e, Transform2D.new(position: position, scale: Vec2.new(scale.to_f32, scale.to_f32)))
      world.add(e, Sprite.new(Vec2.new(clip.width.to_f32, clip.height.to_f32), Color::WHITE,
        texture: clip.texture, z: z.to_f32, uv_min: uv_min, uv_size: uv_size))
      world.add(e, AsepriteAnimation.new(clip, cursor))
      e
    end

    # Registers the per-frame animation system (Update): advances every AsepriteAnimation by the
    # frame's delta time and writes the current frame's UVs into its Sprite.
    class AsepritePlugin < Plugin
      def build(app : App) : Nil
        app.add_system(Schedule::Update) do |world, _cmd|
          dt = world.resource(Flock::Time).delta.to_f32 * 1000.0f32
          world.query(AsepriteAnimation, Sprite) do |_e, ap, sp|
            a = ap.value
            next unless a.cursor.playing
            a.cursor = a.cursor.tick(dt, a.clip.durations)
            ap.value = a
            uv_min, uv_size = a.clip.uv(a.cursor.index)
            s = sp.value
            s.uv_min = uv_min
            s.uv_size = uv_size
            s.texture = a.clip.texture
            sp.value = s
          end
        end
      end
    end
  end
end
