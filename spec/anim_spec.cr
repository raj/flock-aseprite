require "spec"
require "../src/flock/aseprite/anim"

private alias Cursor = Flock::Aseprite::Cursor
private alias Dir = Flock::Aseprite::LoopDir

# Advance `c` `steps` times, collecting the frame index after each step (including the start).
private def indices(c : Cursor, steps : Int32) : Array(Int32)
  arr = [c.index]
  steps.times { c = c.advance; arr << c.index }
  arr
end

describe Flock::Aseprite::Cursor do
  it "starts on the correct frame + sweep direction per loop direction" do
    Cursor.start(0, 3, Dir::Forward).index.should eq(0)
    Cursor.start(0, 3, Dir::Reverse).index.should eq(3) # reverse starts at `to`
    pp = Cursor.start(0, 3, Dir::PingPong)
    pp.index.should eq(0); pp.forward.should be_true
    ppr = Cursor.start(0, 3, Dir::PingPongReverse)
    ppr.index.should eq(3); ppr.forward.should be_false # reverse-starting ping-pong
  end

  it "plays forward and loops" do
    indices(Cursor.start(0, 2, Dir::Forward), 5).should eq([0, 1, 2, 0, 1, 2])
  end

  it "plays reverse and loops" do
    indices(Cursor.start(0, 2, Dir::Reverse), 5).should eq([2, 1, 0, 2, 1, 0])
  end

  it "plays ping-pong (forward-starting) without repeating the endpoints" do
    indices(Cursor.start(0, 2, Dir::PingPong), 8).should eq([0, 1, 2, 1, 0, 1, 2, 1, 0])
  end

  it "plays ping-pong-reverse (reverse-starting)" do
    indices(Cursor.start(0, 2, Dir::PingPongReverse), 6).should eq([2, 1, 0, 1, 2, 1, 0])
  end

  it "holds a single-frame animation" do
    indices(Cursor.start(4, 4, Dir::Forward), 3).should eq([4, 4, 4, 4])
  end

  it "stops a single-frame animation after a finite repeat, holding its frame" do
    c = Cursor.start(4, 4, Dir::Forward, repeat: 2)
    c = c.advance
    c.playing.should be_true # first pass done, one more to go
    c.index.should eq(4)
    c = c.advance
    c.playing.should be_false # finite repeat exhausted
    c.index.should eq(4)
  end

  it "stops a single-frame animation via tick with a finite repeat" do
    c = Cursor.start(4, 4, Dir::Forward, repeat: 1)
    c = c.tick(100.0f32, [100]) # one frame's worth of time -> one loop -> stops
    c.playing.should be_false
    c.index.should eq(4)
  end

  it "stops after `repeat` passes, holding the last frame" do
    c = Cursor.start(0, 2, Dir::Forward, repeat: 1)
    indices(c, 3).should eq([0, 1, 2, 2]) # plays 0,1,2 then freezes on the last frame (2), not 0
    3.times { c = c.advance }
    c.playing.should be_false
    c.index.should eq(2)
  end

  it "counts each ping-pong direction as one repeat, as Aseprite does" do
    stop = ->(dir : Dir, repeat : Int32) { indices(Cursor.start(0, 2, dir, repeat: repeat), 7) }
    stop.call(Dir::PingPong, 1).should eq([0, 1, 2, 2, 2, 2, 2, 2]) # one way only
    stop.call(Dir::PingPong, 2).should eq([0, 1, 2, 1, 0, 0, 0, 0]) # there and back
    stop.call(Dir::PingPong, 3).should eq([0, 1, 2, 1, 0, 1, 2, 2])
    stop.call(Dir::PingPongReverse, 1).should eq([2, 1, 0, 0, 0, 0, 0, 0])
    stop.call(Dir::PingPongReverse, 2).should eq([2, 1, 0, 1, 2, 2, 2, 2])

    c = Cursor.start(0, 2, Dir::PingPong, repeat: 1)
    2.times { c = c.advance }
    c.playing.should be_true # the endpoint is displayed for its whole duration
    c.advance.playing.should be_false
  end

  it "advances by elapsed time using per-frame durations" do
    dur = [100, 100, 100]
    c = Cursor.start(0, 2, Dir::Forward)
    c = c.tick(100.0f32, dur); c.index.should eq(1)
    c = c.tick(250.0f32, dur); c.index.should eq(0); c.timer.should be_close(50.0f32, 0.01) # wrapped 1->2->0
  end
end
