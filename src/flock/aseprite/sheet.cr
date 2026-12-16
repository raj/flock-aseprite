require "json"
require "./ase"

module Flock
  module Aseprite
    # Parses the Aseprite JSON spritesheet export (File ▸ Export Sprite Sheet ▸ "JSON Data",
    # either the Array or Hash "frames" layout). Frames become regions into the exported PNG
    # atlas rather than composited pixels; `Document#image_path` points at that PNG. Still pure
    # Crystal / headless — the render layer loads the PNG. The image path is trusted: it may be
    # absolute or leave the JSON's directory.
    def self.parse_sheet_file(json_path : String) : Document
      doc = parse_sheet(File.read(json_path))
      if img = doc.image_path
        doc.image_path = File.expand_path(img, File.dirname(json_path)) # PNG sits next to the JSON
      end
      doc
    end

    # Raises an exception starting with "malformed Aseprite JSON sheet" on invalid input.
    def self.parse_sheet(json : String) : Document
      parse_sheet_json(json)
    rescue ex
      raise ex if ex.message.try(&.starts_with?("malformed Aseprite JSON sheet"))
      # JSON::Any raises assorted types, plain Exception included.
      raise Exception.new("malformed Aseprite JSON sheet (#{ex.class}: #{ex.message})", ex)
    end

    private def self.parse_sheet_json(json : String) : Document
      data = JSON.parse(json)

      # "frames" is an array of entries, or an object keyed by filename (insertion order kept).
      fj = data["frames"]? || raise "malformed Aseprite JSON sheet: missing \"frames\""
      entries = fj.as_a? || fj.as_h?.try(&.values) || [] of JSON::Any

      frames = [] of Frame
      canvas_w = 0
      canvas_h = 0
      trimmed = false
      entries.each do |e|
        fr = e["frame"]
        fw = fr["w"].as_i; fh = fr["h"].as_i
        frames << Frame.new(fr["x"].as_i, fr["y"].as_i, fw, fh, e["duration"]?.try(&.as_i) || 100)
        if ss = e["sourceSize"]?
          canvas_w = ss["w"].as_i if canvas_w == 0
          canvas_h = ss["h"].as_i if canvas_h == 0
          trimmed = true if fw != ss["w"].as_i || fh != ss["h"].as_i
        elsif canvas_w == 0
          canvas_w = fw; canvas_h = fh
        end
      end
      # Trim packs each frame to its non-empty bounds, so the atlas rect no longer matches the
      # canvas the sprite quad is sized to — the render layer doesn't reposition trimmed frames.
      if trimmed
        STDERR.puts "[flock-aseprite] sheet has trimmed frames; export with Trim disabled for correct placement"
      end

      meta = data["meta"]? || raise "malformed Aseprite JSON sheet: missing \"meta\" object"
      raise "malformed Aseprite JSON sheet: no frames" if frames.empty?
      atlas_w = meta["size"]?.try(&.["w"].as_i) || 0
      atlas_h = meta["size"]?.try(&.["h"].as_i) || 0

      tags = [] of Tag
      meta["frameTags"]?.try(&.as_a).try &.each do |t|
        dir = case t["direction"]?.try(&.as_s)
              when "reverse"          then LoopDir::Reverse
              when "pingpong"         then LoopDir::PingPong
              when "pingpong_reverse" then LoopDir::PingPongReverse
              else                         LoopDir::Forward
              end
        repeat = 0
        if rj = t["repeat"]?
          repeat = (rj.as_s?.try(&.to_i?) || rj.as_i?) || 0
        end
        tags << Tag.new(t["name"].as_s, t["from"].as_i, t["to"].as_i, dir, repeat)
      end
      tags.map! { |t| clamp_tag(t, frames.size) }

      slices = [] of Slice
      meta["slices"]?.try(&.as_a).try &.each do |s|
        keys = [] of SliceKey
        s["keys"].as_a.each do |k|
          b = k["bounds"]
          px = py = nil
          if pv = k["pivot"]?
            px = pv["x"].as_i; py = pv["y"].as_i
          end
          cx = cy = cw = ch = nil
          if c = k["center"]?
            cx = c["x"].as_i; cy = c["y"].as_i; cw = c["w"].as_i; ch = c["h"].as_i
          end
          keys << SliceKey.new(k["frame"].as_i, b["x"].as_i, b["y"].as_i, b["w"].as_i, b["h"].as_i,
            px, py, cx, cy, cw, ch)
        end
        slices << Slice.new(s["name"].as_s, keys)
      end

      Document.new(canvas_w, canvas_h, atlas_w, atlas_h, frames, tags, slices,
        image_path: meta["image"]?.try(&.as_s))
    end
  end
end
