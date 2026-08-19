require "./ase"

module Flock
  module Aseprite
    # Headless animation cursor: the pure playback state machine over a frame range, with no GPU
    # dependency so it can be unit-tested directly. `AsepriteAnimation` (render.cr) wraps one of
    # these plus the atlas clip.
    struct Cursor
      property from : Int32
      property to : Int32
      property direction : LoopDir
      property index : Int32
      property forward : Bool  # ping-pong: current sweep direction
      property timer : Float32 # ms accumulated on the current frame
      property speed : Float32
      property playing : Bool
      property repeat : Int32 # 0 = loop forever
      property loops : Int32  # completed loops (for `repeat`)

      def initialize(@from, @to, @direction, @index, @forward, @timer, @speed, @playing, @repeat, @loops)
      end

      # A fresh cursor positioned at the correct start frame + sweep direction for `dir`:
      # Forward/PingPong start at `from` going forward; Reverse/PingPongReverse start at `to`.
      def self.start(from : Int32, to : Int32, dir : LoopDir = LoopDir::Forward,
                     repeat : Int32 = 0, speed : Number = 1.0, playing : Bool = true) : Cursor
        idx, fwd = case dir
                   when .reverse?           then {to, true}
                   when .ping_pong_reverse? then {to, false}
                   else                          {from, true} # forward, ping-pong
                   end
        new(from, to, dir, idx, fwd, 0.0f32, speed.to_f32, playing, repeat, 0)
      end

      # Accumulates `dt_ms` and advances across as many frames as elapsed, using per-frame
      # `durations` (indexed by frame index). Returns the updated cursor.
      def tick(dt_ms : Float32, durations : Array(Int32)) : Cursor
        c = self
        return c unless c.playing
        c.timer += dt_ms * c.speed
        guard = 0
        while c.playing && c.timer >= frame_ms(c.index, durations) && (guard += 1) < 4096
          c.timer -= frame_ms(c.index, durations)
          c = c.advance
        end
        c
      end

      # Advances exactly one frame within [from, to], honoring the loop direction and `repeat`.
      # When `repeat` completes, playback stops holding the last displayed (endpoint) frame.
      def advance : Cursor
        c = self
        if c.from == c.to
          # Single-frame animation: it holds the one frame, but a finite `repeat` still has to
          # end. Count one loop per advance so a 1-frame clip with repeat>0 eventually stops.
          return c unless c.playing
          if c.repeat > 0
            c.loops += 1
            c.playing = false if c.loops >= c.repeat
          end
          return c
        end
        case c.direction
        when .forward?
          c.index >= c.to ? c.end_pass(c.from) : begin
            c.index += 1; c
          end
        when .reverse?
          c.index <= c.from ? c.end_pass(c.to) : begin
            c.index -= 1; c
          end
        else # ping-pong (forward- or reverse-starting)
          c.step_pingpong
        end
      end

      # One-directional (forward/reverse) endpoint: count the loop; stop holding the endpoint, or
      # wrap back to `reset_to`.
      protected def end_pass(reset_to : Int32) : Cursor
        c = self
        if c.repeat > 0
          c.loops += 1
          if c.loops >= c.repeat
            c.playing = false
            return c # hold the endpoint frame
          end
        end
        c.index = reset_to
        c
      end

      protected def step_pingpong : Cursor
        c = self
        completes_at_from = c.direction.ping_pong? # PingPong completes back at `from`; reverse at `to`
        if c.forward
          if c.index >= c.to
            return c.pingpong_end(false) unless completes_at_from
            c.forward = false; c.index -= 1
          else
            c.index += 1
          end
        else
          if c.index <= c.from
            return c.pingpong_end(true) if completes_at_from
            c.forward = true; c.index += 1
          else
            c.index -= 1
          end
        end
        c
      end

      protected def pingpong_end(next_forward : Bool) : Cursor
        c = self
        if c.repeat > 0
          c.loops += 1
          if c.loops >= c.repeat
            c.playing = false
            return c # hold the endpoint frame
          end
        end
        c.forward = next_forward
        c.index += next_forward ? 1 : -1
        c
      end

      private def frame_ms(i : Int32, durations : Array(Int32)) : Float32
        d = durations[i]? || 100
        d <= 0 ? 1.0f32 : d.to_f32
      end
    end
  end
end
