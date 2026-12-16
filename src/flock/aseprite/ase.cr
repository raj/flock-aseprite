require "compress/zlib"

module Flock
  # Aseprite asset support for Flock. This file is the pure-Crystal, headless core: it parses
  # native `.aseprite`/`.ase` files (and holds the shared data model reused by the JSON export
  # parser in `sheet.cr`). No GPU dependency — usable for tooling and unit tests.
  module Aseprite
    # Tag loop direction (Aseprite animation tags).
    enum LoopDir : UInt8
      Forward         = 0
      Reverse         = 1
      PingPong        = 2
      PingPongReverse = 3
    end

    # A named animation range over the frame list (Aseprite tag).
    struct Tag
      getter name : String
      getter from : Int32
      getter to : Int32
      getter direction : LoopDir
      getter repeat : Int32 # 0 = loop forever

      def initialize(@name, @from, @to, @direction = LoopDir::Forward, @repeat = 0)
      end
    end

    # One key of a slice: a rect (+ optional pivot and 9-slice center) valid from `frame` on.
    struct SliceKey
      getter frame : Int32
      getter x : Int32
      getter y : Int32
      getter w : Int32
      getter h : Int32
      getter pivot_x : Int32?
      getter pivot_y : Int32?
      getter center_x : Int32?
      getter center_y : Int32?
      getter center_w : Int32?
      getter center_h : Int32?

      def initialize(@frame, @x, @y, @w, @h, @pivot_x = nil, @pivot_y = nil,
                     @center_x = nil, @center_y = nil, @center_w = nil, @center_h = nil)
      end
    end

    # A named slice (hitbox / pivot / 9-slice region) with per-frame keys.
    struct Slice
      getter name : String
      getter keys : Array(SliceKey)

      def initialize(@name, @keys)
      end
    end

    # One animation frame: a rectangle within the document's atlas + its display duration.
    struct Frame
      getter x : Int32
      getter y : Int32
      getter w : Int32
      getter h : Int32
      getter duration_ms : Int32

      def initialize(@x, @y, @w, @h, @duration_ms)
      end
    end

    # A parsed Aseprite document. The native parser composites every frame and packs them
    # left-to-right into `atlas_pixels` (one RGBA8 image, `atlas_width`×`atlas_height`), in a
    # single row as long as it fits in MAX_ATLAS_SIZE, else in several (see `Frame#y`). The
    # JSON-export parser leaves `atlas_pixels` nil and sets `image_path` to the PNG atlas.
    class Document
      getter width : Int32  # per-frame canvas width
      getter height : Int32 # per-frame canvas height
      getter atlas_width : Int32
      getter atlas_height : Int32
      getter frames : Array(Frame)
      getter tags : Array(Tag)
      getter slices : Array(Slice)
      property atlas_pixels : Bytes?
      property image_path : String?

      def initialize(@width, @height, @atlas_width, @atlas_height,
                     @frames, @tags, @slices, @atlas_pixels = nil, @image_path = nil)
      end

      def frame_count : Int32
        @frames.size
      end

      def tag(name : String) : Tag?
        @tags.find { |t| t.name == name }
      end

      def slice(name : String) : Slice?
        @slices.find { |s| s.name == name }
      end
    end

    # Little-endian cursor over the file bytes (Aseprite stores everything little-endian).
    private class Reader
      property pos : Int32 = 0

      def initialize(@b : Bytes)
      end

      def skip(n : Int32) : Nil
        @pos += n
      end

      def byte : UInt8
        v = @b[@pos]; @pos += 1; v
      end

      def word : UInt16
        v = @b[@pos].to_u16 | (@b[@pos + 1].to_u16 << 8); @pos += 2; v
      end

      def short : Int16
        word.to_i16! # reinterpret the 16 bits as signed
      end

      def dword : UInt32
        v = @b[@pos].to_u32 | (@b[@pos + 1].to_u32 << 8) | (@b[@pos + 2].to_u32 << 16) | (@b[@pos + 3].to_u32 << 24)
        @pos += 4; v
      end

      def long : Int32
        dword.to_i32!
      end

      def string : String
        n = word.to_i
        s = String.new(@b[@pos, n]); @pos += n; s
      end

      def bytes(n : Int32) : Bytes
        s = @b[@pos, n]; @pos += n; s
      end
    end

    private struct LayerInfo
      getter visible : Bool
      getter type : Int32 # 0 = normal image, 1 = group, 2 = tilemap
      getter opacity : Int32
      getter name : String
      getter background : Bool # the Background layer: opaque, has no transparent color index
      getter reference : Bool  # a tracing aid: shown in the editor, never part of the sprite

      def initialize(@visible, @type, @opacity, @name, @background = false, @reference = false)
      end
    end

    private struct Cel
      getter layer : Int32
      getter x : Int32
      getter y : Int32
      getter opacity : Int32
      getter w : Int32
      getter h : Int32
      getter raw : Bytes?  # source pixels (RGBA/grayscale/indexed, per color depth)
      getter link : Int32? # linked frame index (cel type 1)

      def initialize(@layer, @x, @y, @opacity, @w, @h, @raw, @link)
      end
    end

    MAGIC       = 0xA5E0
    FRAME_MAGIC = 0xF1FA

    # Sanity cap on pixel-buffer allocations (atlas + cels) derived from (possibly corrupt)
    # headers: 256 MiB. Anything at or above this is treated as malformed instead of OOM-ing.
    MAX_PIXEL_BYTES = 256 * 1024 * 1024

    # Largest atlas side the frames are packed into: the texture size every WebGPU device
    # supports by default.
    MAX_ATLAS_SIZE = 8192

    # Reads and parses a `.aseprite`/`.ase` file into a `Document` (frames composited on the CPU).
    def self.parse_file(path : String) : Document
      parse(File.read(path).to_slice)
    end

    def self.parse(bytes : Bytes) : Document
      r = Reader.new(bytes)
      r.dword # file size
      raise "not an Aseprite file (bad magic)" unless r.word.to_i == MAGIC
      num_frames = r.word.to_i
      width = r.word.to_i
      height = r.word.to_i
      depth = r.word.to_i # bits per pixel: 32 RGBA, 16 grayscale, 8 indexed
      unless depth == 8 || depth == 16 || depth == 32
        raise "malformed Aseprite: invalid color depth #{depth} (expected 8, 16, or 32)"
      end
      flags = r.dword
      layer_opacity_valid = (flags & 1) != 0
      r.word           # deprecated speed
      r.dword; r.dword # zero, zero
      transparent = r.byte.to_i
      r.skip(3)
      r.word           # number of colors
      r.byte; r.byte   # pixel width/height
      r.short; r.short # grid x/y
      r.word; r.word   # grid width/height
      r.skip(84)       # reserved (header is 128 bytes total)

      layers = [] of LayerInfo
      cels = {} of Tuple(Int32, Int32) => Cel
      tags = [] of Tag
      slices = [] of Slice
      palette = Array(Tuple(UInt8, UInt8, UInt8, UInt8)).new(256) { {0_u8, 0_u8, 0_u8, 0_u8} }
      modern_palette = false
      durations = Array(Int32).new(num_frames, 100)

      num_frames.times do |fi|
        frame_start = r.pos
        frame_bytes = r.dword.to_i
        raise "malformed Aseprite: frame size #{frame_bytes} < 16" if frame_bytes < 16 # 16-byte frame header
        raise "bad frame magic" unless r.word.to_i == FRAME_MAGIC
        old_chunks = r.word.to_i
        dur = r.word.to_i
        durations[fi] = dur == 0 ? 100 : dur
        r.skip(2)
        new_chunks = r.dword.to_i
        nchunks = new_chunks != 0 ? new_chunks : old_chunks

        nchunks.times do
          chunk_start = r.pos
          csize = r.dword.to_i
          raise "malformed Aseprite: chunk size #{csize} < 6" if csize < 6 # else pos would rewind
          ctype = r.word.to_i
          case ctype
          when 0x2004 then layers << read_layer(r, layer_opacity_valid)
          when 0x2005
            if cel = read_cel(r, chunk_start, csize, depth)
              cels[{fi, cel.layer}] = cel
            end
          when 0x2018 then read_tags(r, tags)
          when 0x2019
            modern_palette = true
            read_palette(r, palette)
          when 0x0004, 0x0011
            # The compact RGB palette. NOT only in old files: Aseprite >= 1.3.5 writes 0x0004
            # alone whenever the palette has no alpha. Ignored next to a 0x2019 chunk.
            read_old_palette(r, palette, six_bits: ctype == 0x0011) unless modern_palette
          when 0x2022 then slices << read_slice(r)
          else
            # color profile / user data / tileset / etc. — skipped
          end
          r.pos = chunk_start + csize # jump past the chunk regardless of what we read
        end
        r.pos = frame_start + frame_bytes
      end

      # Composite each frame (bottom-to-top over visible image layers) into the atlas: one row
      # if the frames fit in MAX_ATLAS_SIZE, else as many as needed.
      # Size math runs in Int64 and is bounds-checked: corrupt headers must not overflow
      # into a negative/huge allocation.
      columns = width > 0 ? (MAX_ATLAS_SIZE // width).clamp(1, Math.max(1, num_frames)) : 1
      rows = (num_frames + columns - 1) // columns
      atlas_w64 = width.to_i64 * columns
      atlas_h64 = height.to_i64 * rows
      atlas_bytes = atlas_w64 * atlas_h64 * 4
      unless atlas_bytes > 0 && atlas_bytes <= MAX_PIXEL_BYTES
        raise "malformed Aseprite: atlas allocation #{atlas_bytes} bytes out of bounds"
      end
      atlas_w = atlas_w64.to_i32
      atlas = Bytes.new(atlas_bytes.to_i32, 0_u8)
      frames = [] of Frame
      num_frames.times do |fi|
        fx = (fi % columns) * width
        fy = (fi // columns) * height
        composite(atlas, atlas_w, fx, fy, fi, width, height, layers, cels, depth, palette, transparent)
        frames << Frame.new(fx, fy, width, height, durations[fi])
      end

      tags.map! { |t| clamp_tag(t, num_frames) }
      Document.new(width, height, atlas_w, atlas_h64.to_i32, frames, tags, slices, atlas_pixels: atlas)
    rescue ex : IndexError | ArgumentError | OverflowError | KeyError | IO::Error | Compress::Zlib::Error | Compress::Deflate::Error
      raise "malformed or truncated Aseprite file (#{ex.class}: #{ex.message})"
    end

    private def self.read_layer(r : Reader, opacity_valid : Bool) : LayerInfo
      flags = r.word
      type = r.word.to_i
      r.word         # child level
      r.word; r.word # default width/height (unused)
      r.word         # blend mode
      opacity = r.byte.to_i
      r.skip(3)
      name = r.string
      LayerInfo.new((flags & 1) != 0, type, opacity_valid ? opacity : 255, name,
        background: (flags & 8) != 0, reference: (flags & 64) != 0)
    end

    private def self.read_cel(r : Reader, chunk_start : Int32, csize : Int32, depth : Int32) : Cel?
      layer = r.word.to_i
      x = r.short.to_i
      y = r.short.to_i
      opacity = r.byte.to_i
      ctype = r.word.to_i
      r.skip(7) # z-index (2) + 5 reserved, or 7 reserved on pre-1.3 files
      bpp = depth // 8
      case ctype
      when 0 # raw image
        w = r.word.to_i; h = r.word.to_i
        n = cel_pixel_bytes(w, h, bpp)
        avail = chunk_start + csize - r.pos # bytes left in this chunk for the raw pixel payload
        unless n == avail
          raise "malformed Aseprite: raw cel pixel count #{n} does not match chunk payload #{avail}"
        end
        Cel.new(layer, x, y, opacity, w, h, r.bytes(n), nil)
      when 2 # zlib-compressed image
        w = r.word.to_i; h = r.word.to_i
        comp = r.bytes(chunk_start + csize - r.pos)
        Cel.new(layer, x, y, opacity, w, h, inflate(comp, cel_pixel_bytes(w, h, bpp)), nil)
      when 1 # linked cel (reuse another frame's cel for this layer)
        Cel.new(layer, x, y, opacity, 0, 0, nil, r.word.to_i)
      else # 3 = compressed tilemap (unsupported), or unknown
        nil
      end
    end

    # Pixel-buffer byte count for a w×h cel at `bpp` bytes/pixel, computed in Int64 and
    # bounds-checked: corrupt w/h must not overflow into a negative/huge allocation.
    private def self.cel_pixel_bytes(w : Int32, h : Int32, bpp : Int32) : Int32
      n = w.to_i64 * h * bpp
      raise "malformed Aseprite: cel pixel buffer #{n} bytes out of bounds" unless n > 0 && n < MAX_PIXEL_BYTES
      n.to_i32
    end

    private def self.read_tags(r : Reader, tags : Array(Tag)) : Nil
      n = r.word.to_i
      r.skip(8)
      n.times do
        from = r.word.to_i
        to = r.word.to_i
        dir_byte = r.byte
        dir = LoopDir.from_value?(dir_byte) ||
              raise "malformed Aseprite: invalid tag loop direction #{dir_byte} (expected 0..3)"
        repeat = r.word.to_i
        r.skip(6) # reserved
        r.skip(3) # deprecated tag RGB
        r.byte    # extra byte
        name = r.string
        tags << Tag.new(name, from, to, dir, repeat)
      end
    end

    # Clamps a tag's [from, to] into 0...frame_count (files occasionally carry tags pointing
    # past the last frame, which would index air at render time). Warns when it clamps.
    private def self.clamp_tag(tag : Tag, frame_count : Int32) : Tag
      return tag if frame_count <= 0
      from = tag.from.clamp(0, frame_count - 1)
      to = tag.to.clamp(0, frame_count - 1)
      if from != tag.from || to != tag.to
        STDERR.puts "[flock-aseprite] tag '#{tag.name}' range #{tag.from}..#{tag.to} exceeds " \
                    "#{frame_count} frames; clamped to #{from}..#{to}"
        Tag.new(tag.name, from, to, tag.direction, tag.repeat)
      else
        tag
      end
    end

    private def self.read_palette(r : Reader, palette : Array(Tuple(UInt8, UInt8, UInt8, UInt8))) : Nil
      r.dword # new size
      first = r.dword.to_i
      last = r.dword.to_i
      r.skip(8)
      (first..last).each do |i|
        pflags = r.word
        rr = r.byte; gg = r.byte; bb = r.byte; aa = r.byte
        r.string if (pflags & 1) != 0 # optional color name
        palette[i] = {rr, gg, bb, aa} if i >= 0 && i < palette.size
      end
    end

    # Old palette chunks: packets of RGB entries (0..255, or 0..63 when `six_bits`), each
    # skipping some entries first. Always opaque.
    private def self.read_old_palette(r : Reader, palette : Array(Tuple(UInt8, UInt8, UInt8, UInt8)), *,
                                      six_bits : Bool) : Nil
      first = 0
      r.word.times do
        first += r.byte # relative to the previous packet's START, like Aseprite's own reader
        count = r.byte.to_i
        count = 256 if count == 0
        (first...first + count).each do |i|
          rgb = {r.byte, r.byte, r.byte}
          rgb = rgb.map { |c| (c << 2) | (c >> 4) } if six_bits
          palette[i] = {rgb[0], rgb[1], rgb[2], 255_u8} if i < palette.size
        end
      end
    end

    private def self.read_slice(r : Reader) : Slice
      nkeys = r.dword.to_i
      flags = r.dword
      r.dword # reserved
      name = r.string
      has9 = (flags & 1) != 0
      pivot = (flags & 2) != 0
      keys = [] of SliceKey # not pre-sized: nkeys is untrusted (reading runs out of bytes first)
      nkeys.times do
        frame = r.dword.to_i
        x = r.long; y = r.long; w = r.dword.to_i; h = r.dword.to_i
        cx = cy = cw = ch = nil
        if has9
          cx = r.long; cy = r.long; cw = r.dword.to_i; ch = r.dword.to_i
        end
        px = py = nil
        if pivot
          px = r.long; py = r.long
        end
        keys << SliceKey.new(frame, x, y, w, h, px, py, cx, cy, cw, ch)
      end
      Slice.new(name, keys)
    end

    # Inflates zlib cel data, verifying it decompresses to exactly `expected` bytes (a
    # mismatch means the header's w/h/depth disagree with the payload — malformed). Stops one
    # byte past `expected`, so a tiny payload can't inflate without bound.
    private def self.inflate(data : Bytes, expected : Int32) : Bytes
      io = IO::Memory.new(data)
      dst = IO::Memory.new(expected)
      Compress::Zlib::Reader.open(io) { |z| IO.copy(z, dst, expected.to_i64 + 1) }
      got = dst.size
      if got < expected
        raise "malformed Aseprite: zlib cel data truncated (#{got} bytes decompressed, expected #{expected})"
      elsif got > expected
        raise "malformed Aseprite: zlib cel data too long (more than the expected #{expected} bytes)"
      end
      dst.to_slice
    end

    # Decodes the source pixel at byte offset `si` to straight RGBA (0..255). `transparent` is
    # the palette index standing for "no pixel", -1 for none.
    private def self.decode(raw : Bytes, si : Int32, depth : Int32,
                            palette : Array(Tuple(UInt8, UInt8, UInt8, UInt8)), transparent : Int32)
      case depth
      when 32 then {raw[si], raw[si + 1], raw[si + 2], raw[si + 3]}
      when 16 then v = raw[si]; {v, v, v, raw[si + 1]} # grayscale + alpha
      else                                             # 8-bit indexed
        idx = raw[si].to_i
        return {0_u8, 0_u8, 0_u8, 0_u8} if idx == transparent || idx >= palette.size
        palette[idx]
      end
    end

    # Links normally point straight at a real cel; the cap only stops a malformed cycle.
    private MAX_LINKS = 16

    # Alpha-composites (Normal blend, src-over) every visible image layer's cel for `fi` into
    # the atlas cell whose top-left is (base_x, base_y). Blend modes other than Normal are treated as
    # Normal, group visibility is not propagated to children, and per-cel z-index is unsupported
    # (the 2 z-index bytes are skipped in read_cel; cels composite strictly by layer order) —
    # documented limitations.
    private def self.composite(atlas : Bytes, atlas_w : Int32, base_x : Int32, base_y : Int32,
                               fi : Int32, width : Int32, height : Int32,
                               layers : Array(LayerInfo), cels : Hash(Tuple(Int32, Int32), Cel),
                               depth : Int32, palette : Array(Tuple(UInt8, UInt8, UInt8, UInt8)),
                               transparent : Int32) : Nil
      layers.each_with_index do |layer, li|
        next unless layer.visible
        next unless layer.type == 0 # only image layers composite
        next if layer.reference
        cel = cels[{fi, li}]?
        next unless cel
        hops = 0
        while (link = cel.try(&.link)) && (hops += 1) <= MAX_LINKS
          cel = cels[{link, li}]? # linked cels reuse another frame's pixels
        end
        next unless cel
        raw = cel.raw
        next unless raw
        bpp = depth // 8
        layer_a = layer.opacity.to_f32 / 255.0f32 # already gated by the header flag in read_layer
        cel_a = cel.opacity.to_f32 / 255.0f32
        # On the Background layer every index is a color.
        layer_transparent = layer.background ? -1 : transparent

        cel.h.times do |cy|
          dy = cel.y + cy
          next if dy < 0 || dy >= height
          cel.w.times do |cx|
            dx = cel.x + cx
            next if dx < 0 || dx >= width
            sr, sg, sb, sa = decode(raw, (cy * cel.w + cx) * bpp, depth, palette, layer_transparent)
            next if sa == 0
            src_a = (sa.to_f32 / 255.0f32) * cel_a * layer_a
            next if src_a <= 0.0f32
            over(atlas, (((base_y + dy) * atlas_w) + (base_x + dx)) * 4, sr, sg, sb, src_a)
          end
        end
      end
    end

    # Straight-alpha src-over of (sr,sg,sb) with coverage `sa` (0..1) onto the RGBA8 dest at `di`.
    private def self.over(atlas : Bytes, di : Int32, sr : UInt8, sg : UInt8, sb : UInt8, sa : Float32) : Nil
      da = atlas[di + 3].to_f32 / 255.0f32
      out_a = sa + da * (1.0f32 - sa)
      return if out_a <= 0.0f32
      inv = da * (1.0f32 - sa)
      atlas[di] = ((sr.to_f32 * sa + atlas[di].to_f32 * inv) / out_a).clamp(0.0f32, 255.0f32).round.to_u8
      atlas[di + 1] = ((sg.to_f32 * sa + atlas[di + 1].to_f32 * inv) / out_a).clamp(0.0f32, 255.0f32).round.to_u8
      atlas[di + 2] = ((sb.to_f32 * sa + atlas[di + 2].to_f32 * inv) / out_a).clamp(0.0f32, 255.0f32).round.to_u8
      atlas[di + 3] = (out_a * 255.0f32).clamp(0.0f32, 255.0f32).round.to_u8
    end
  end
end
