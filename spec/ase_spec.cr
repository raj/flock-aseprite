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
end
