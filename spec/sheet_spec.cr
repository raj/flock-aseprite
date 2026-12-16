require "./spec_helper"
require "../src/flock/aseprite/sheet"

JSON_ARRAY = <<-JSON
{
  "frames": [
    { "filename": "walk 0", "frame": {"x":0,"y":0,"w":16,"h":24}, "sourceSize": {"w":16,"h":24}, "duration": 120 },
    { "filename": "walk 1", "frame": {"x":16,"y":0,"w":16,"h":24}, "sourceSize": {"w":16,"h":24}, "duration": 80 }
  ],
  "meta": {
    "app": "aseprite", "image": "hero.png", "format": "RGBA8888",
    "size": {"w":32,"h":24}, "scale": "1",
    "frameTags": [ {"name":"walk","from":0,"to":1,"direction":"pingpong","repeat":"3"} ],
    "slices": [ {"name":"hit","keys":[{"frame":0,"bounds":{"x":2,"y":3,"w":10,"h":18},"pivot":{"x":8,"y":24}}]} ]
  }
}
JSON

describe "Flock::Aseprite.parse_sheet" do
  it "reads frames, durations, atlas size and image" do
    doc = Flock::Aseprite.parse_sheet(JSON_ARRAY)
    doc.frame_count.should eq(2)
    doc.width.should eq(16)
    doc.height.should eq(24)
    doc.atlas_width.should eq(32)
    doc.atlas_height.should eq(24)
    doc.image_path.should eq("hero.png")
    doc.frames[0].x.should eq(0)
    doc.frames[1].x.should eq(16)
    doc.frames[0].duration_ms.should eq(120)
    doc.frames[1].duration_ms.should eq(80)
  end

  it "reads tags (direction + repeat) and slices (pivot)" do
    doc = Flock::Aseprite.parse_sheet(JSON_ARRAY)
    t = doc.tag("walk").not_nil!
    t.from.should eq(0)
    t.to.should eq(1)
    t.direction.should eq(Flock::Aseprite::LoopDir::PingPong)
    t.repeat.should eq(3)

    s = doc.slice("hit").not_nil!
    k = s.keys[0]
    k.w.should eq(10)
    k.pivot_x.should eq(8)
    k.pivot_y.should eq(24)
  end

  it "also accepts the Hash frames layout" do
    hash_json = JSON_ARRAY.gsub("\"frames\": [", "\"frames\": {")
      .gsub(%({ "filename": "walk 0", "frame"), %("walk 0": { "frame"))
      .gsub(%({ "filename": "walk 1", "frame"), %("walk 1": { "frame"))
      .gsub("  ],\n  \"meta\"", "  },\n  \"meta\"")
    doc = Flock::Aseprite.parse_sheet(hash_json)
    doc.frame_count.should eq(2)
    doc.frames[1].x.should eq(16)
  end

  it "clamps out-of-bounds frameTags ranges" do
    json = JSON_ARRAY.gsub(%("from":0,"to":1), %("from":2,"to":9))
    doc = Flock::Aseprite.parse_sheet(json)
    t = doc.tag("walk").not_nil!
    t.from.should eq(1) # clamped into 0...frame_count (2 frames)
    t.to.should eq(1)
  end

  it "raises a clear error when \"meta\" is missing" do
    expect_raises(Exception, /missing "meta"/) do
      Flock::Aseprite.parse_sheet(%({"frames": []}))
    end
  end

  it "raises a clean malformed error when \"frames\" is missing" do
    expect_raises(Exception, /malformed Aseprite JSON sheet.*missing "frames"/) do
      Flock::Aseprite.parse_sheet(%({"meta": {}}))
    end
  end

  it "raises a clean malformed error when a frame is missing \"x\"" do
    json = JSON_ARRAY.gsub(%("x":0,"y":0,"w":16,"h":24), %("y":0,"w":16,"h":24))
    expect_raises(Exception, /malformed Aseprite JSON sheet/) do
      Flock::Aseprite.parse_sheet(json)
    end
  end

  it "reports any other malformed content as such" do
    {"[]", %({"frames": [1], "meta": {}}), %({"frames": [], "meta": {}}),
     %({"frames": [{"frame": {"x": 99999999999, "y": 0, "w": 1, "h": 1}}], "meta": {}})}.each do |json|
      expect_raises(Exception, /malformed Aseprite JSON sheet/) { Flock::Aseprite.parse_sheet(json) }
    end
  end
end
