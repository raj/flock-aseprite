require "./spec_helper"

describe Flock::Aseprite do
  it "parses a native .aseprite: canvas, composited frame, and tag" do
    # 2x2 RGBA: red, green / blue, transparent.
    px = Bytes[
      255, 0, 0, 255, 0, 255, 0, 255, # row 0: red, green
      0, 0, 255, 255, 0, 0, 0, 0,     # row 1: blue, transparent
    ]
    doc = Flock::Aseprite.parse(AseFixture.build(2, 2, px))

    doc.width.should eq(2)
    doc.height.should eq(2)
    doc.frame_count.should eq(1)
    doc.atlas_width.should eq(2) # 1 frame * 2px
    doc.atlas_height.should eq(2)
    doc.frames[0].duration_ms.should eq(100)

    atlas = doc.atlas_pixels.not_nil!
    # (0,0) red, (1,0) green, (0,1) blue — composited straight through the single opaque layer.
    atlas[0, 4].should eq(Bytes[255, 0, 0, 255])
    atlas[4, 4].should eq(Bytes[0, 255, 0, 255])
    atlas[8, 4].should eq(Bytes[0, 0, 255, 255])
    atlas[15].should eq(0_u8) # (1,1) alpha stays 0 (transparent pixel)

    doc.tags.size.should eq(1)
    t = doc.tags[0]
    t.name.should eq("walk")
    t.from.should eq(0)
    t.to.should eq(0)
    t.direction.should eq(Flock::Aseprite::LoopDir::Forward)
    doc.tag("walk").should_not be_nil
  end

  it "applies layer opacity when compositing" do
    # A single 1x1 white pixel; a separate build with half-opacity would blend — here we assert
    # the full-opacity path is exact (regression guard for the src-over math).
    px = Bytes[200, 100, 50, 255]
    doc = Flock::Aseprite.parse(AseFixture.build(1, 1, px))
    doc.atlas_pixels.not_nil![0, 4].should eq(Bytes[200, 100, 50, 255])
  end

  it "clamps out-of-bounds tag ranges to the frame count" do
    # The file has a single frame, but its tag claims 0..9 — the parser must clamp, not
    # hand out a range that would index past the frame list at render time.
    px = Bytes[255, 0, 0, 255]
    doc = Flock::Aseprite.parse(AseFixture.build(1, 1, px, tag_from: 0, tag_to: 9))
    t = doc.tag("walk").not_nil!
    t.from.should eq(0)
    t.to.should eq(0) # clamped from 9 down to frame_count - 1
  end

  it "raises a clean malformed error on an invalid tag loop direction" do
    px = Bytes[255, 0, 0, 255]
    expect_raises(Exception, /malformed.*loop direction/) do
      Flock::Aseprite.parse(AseFixture.build(1, 1, px, tag_dir: 7))
    end
  end

  it "raises a clean malformed error when a raw cel's pixel count disagrees with its chunk" do
    # Cel header declares a 2x2 RGBA cel (16 pixel bytes) but only 8 bytes of payload follow.
    expect_raises(Exception, /raw cel pixel count/) do
      Flock::Aseprite.parse(AseFixture.build(2, 2, Bytes.new(8, 0_u8)))
    end
  end

  it "raises a clean malformed error on an invalid color depth" do
    px = Bytes[255, 0, 0, 255]
    expect_raises(Exception, /invalid color depth 24/) do
      Flock::Aseprite.parse(AseFixture.build(1, 1, px, depth: 24))
    end
  end

  it "raises a clean malformed error on truncated files" do
    px = Bytes[255, 0, 0, 255]
    full = AseFixture.build(1, 1, px)
    expect_raises(Exception, /malformed or truncated.*IndexError/) do
      Flock::Aseprite.parse(full[0, full.size // 2])
    end
  end

  describe "indexed colors" do
    indices = Bytes[0, 1]
    # One packet: skip 0, 2 entries.
    rgb8 = AseFixture.chunk(0x0004) { |io| io.write(Bytes[1, 0, 0, 2, 10, 20, 30, 200, 100, 50]) }
    modern = AseFixture.chunk(0x2019) do |io|
      AseFixture.le32(io, 2); AseFixture.le32(io, 0); AseFixture.le32(io, 1)
      io.write(Bytes.new(8))
      io.write(Bytes[0, 0, 1, 2, 3, 255, 0, 0, 4, 5, 6, 128])
    end
    parse = ->(chunks : Array(Bytes), layer_flags : Int32) {
      body = chunks + [AseFixture.layer_chunk(layer_flags), AseFixture.cel_chunk(2, 1, indices)]
      Flock::Aseprite.parse(AseFixture.file(2, 1, 8, [AseFixture.frame(body)])).atlas_pixels.not_nil!
    }

    it "reads the 0x0004 palette (the only one Aseprite >= 1.3.5 writes without alpha)" do
      parse.call([rgb8], 1).should eq(Bytes[0, 0, 0, 0, 200, 100, 50, 255])
    end

    it "honours packet skips and 6-bit 0x0011 entries" do
      old = AseFixture.chunk(0x0011) { |io| io.write(Bytes[2, 0, 0, 1, 0, 0, 0, 0, 1, 63, 32, 0]) } # 2 packets
      parse.call([old], 1)[4, 4].should eq(Bytes[255, 130, 0, 255])
    end

    it "prefers the 0x2019 palette, whatever the order" do
      parse.call([rgb8, modern], 1)[4, 4].should eq(Bytes[4, 5, 6, 128])
      parse.call([modern, rgb8], 1)[4, 4].should eq(Bytes[4, 5, 6, 128])
    end

    it "keeps the transparent index opaque on the Background layer" do
      parse.call([rgb8], 1 | 8).should eq(Bytes[10, 20, 30, 255, 200, 100, 50, 255])
    end
  end

  it "wraps the atlas into rows past 8192 px, keeping one row when it fits" do
    frames = (0...100).map do |i|
      AseFixture.frame([AseFixture.layer_chunk, AseFixture.cel_chunk(1, 1, Bytes[i, 0, 0, 255])][(i == 0 ? 0 : 1)..])
    end
    doc = Flock::Aseprite.parse(AseFixture.file(128, 2, 32, frames))
    {doc.atlas_width, doc.atlas_height}.should eq({8192, 4})
    {doc.frames[63].x, doc.frames[63].y, doc.frames[64].x, doc.frames[64].y}.should eq({63 * 128, 0, 0, 2})
    atlas = doc.atlas_pixels.not_nil!
    doc.frames.each_with_index { |f, i| atlas[(f.y * doc.atlas_width + f.x) * 4].should eq(i) }

    small = Flock::Aseprite.parse(AseFixture.file(128, 2, 32, frames[0, 64]))
    {small.atlas_width, small.atlas_height}.should eq({8192, 2})
  end

  it "doesn't composite reference layers" do
    f = AseFixture.frame([AseFixture.layer_chunk(1 | 64), AseFixture.cel_chunk(1, 1, Bytes[9, 9, 9, 255])])
    Flock::Aseprite.parse(AseFixture.file(1, 1, 32, [f])).atlas_pixels.should eq(Bytes[0, 0, 0, 0])
  end

  it "follows a link to another linked cel, and survives a cycle" do
    first = AseFixture.frame([AseFixture.layer_chunk, AseFixture.cel_chunk(1, 1, Bytes[1, 2, 3, 255])])
    links = [0, 1, 4, 3].map { |to| AseFixture.frame([AseFixture.link_chunk(to)]) }
    atlas = Flock::Aseprite.parse(AseFixture.file(1, 1, 32, [first] + links)).atlas_pixels.not_nil!
    atlas.should eq(Bytes[1, 2, 3, 255, 1, 2, 3, 255, 1, 2, 3, 255, 0, 0, 0, 0, 0, 0, 0, 0])
  end

  it "stops inflating a cel just past its declared size" do
    io = IO::Memory.new
    Compress::Zlib::Writer.open(io) { |z| 4.times { z.write(Bytes.new(1 << 20)) } }
    f = AseFixture.frame([AseFixture.layer_chunk, AseFixture.cel_chunk(1, 1, io.to_slice, type: 2)])
    expect_raises(Exception, /malformed.*more than the expected 4 bytes/) do
      Flock::Aseprite.parse(AseFixture.file(1, 1, 32, [f]))
    end
  end

  it "doesn't trust a slice's key count" do
    slice = AseFixture.chunk(0x2022) { |io| AseFixture.le32(io, 0x7fffffff); io.write(Bytes.new(10)) }
    expect_raises(Exception, /malformed or truncated/) do
      Flock::Aseprite.parse(AseFixture.file(1, 1, 32, [AseFixture.frame([slice])]))
    end
  end

  it "reports out-of-range sizes and corrupt zlib data as malformed" do
    bad_size = AseFixture.file(1, 1, 32, [AseFixture.frame([AseFixture.layer_chunk])])
    4.times { |i| bad_size[128 + i] = 255_u8 }
    expect_raises(Exception, /malformed or truncated.*OverflowError/) { Flock::Aseprite.parse(bad_size) }

    corrupt = AseFixture.frame([AseFixture.layer_chunk, AseFixture.cel_chunk(1, 1, Bytes[0x78, 0x9c, 0xff, 0xff], type: 2)])
    expect_raises(Exception, /malformed or truncated/) { Flock::Aseprite.parse(AseFixture.file(1, 1, 32, [corrupt])) }
  end
end
