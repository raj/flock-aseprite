require "spec"
require "../src/flock/aseprite/ase"

# Builds a minimal but valid `.aseprite` byte buffer for tests (no Aseprite install needed).
module AseFixture
  extend self

  def le16(io : IO, v : Int) : Nil
    io.write_byte((v & 0xFF).to_u8)
    io.write_byte(((v >> 8) & 0xFF).to_u8)
  end

  def le32(io : IO, v : Int) : Nil
    4.times { |i| io.write_byte(((v >> (8 * i)) & 0xFF).to_u8) }
  end

  # A chunk = DWORD size (incl. this 6-byte header) + WORD type + body.
  def chunk(type : Int, & : IO ->) : Bytes
    body = IO::Memory.new
    yield body
    b = body.to_slice
    res = IO::Memory.new
    le32(res, b.size + 6)
    le16(res, type)
    res.write(b)
    res.to_slice
  end

  def ase_string(io : IO, s : String) : Nil
    le16(io, s.bytesize)
    io << s
  end

  # A one-frame RGBA document: `width`×`height`, one visible layer, a raw cel with `pixels`
  # (width*height*4 RGBA bytes), and one tag "walk" (configurable from/to/direction).
  def build(width : Int32, height : Int32, pixels : Bytes, *,
            tag_from : Int32 = 0, tag_to : Int32 = 0, tag_dir : Int32 = 0, depth : Int32 = 32) : Bytes
    layer = chunk(0x2004) do |io|
      le16(io, 1)              # flags: visible
      le16(io, 0)              # type: normal image
      le16(io, 0)              # child level
      le16(io, 0); le16(io, 0) # default w/h
      le16(io, 0)              # blend: normal
      io.write_byte(255_u8)    # opacity
      3.times { io.write_byte(0_u8) }
      ase_string(io, "L")
    end

    cel = chunk(0x2005) do |io|
      le16(io, 0)                     # layer index
      le16(io, 0)                     # x
      le16(io, 0)                     # y
      io.write_byte(255_u8)           # opacity
      le16(io, 0)                     # cel type: raw image
      7.times { io.write_byte(0_u8) } # z-index + reserved
      le16(io, width)
      le16(io, height)
      io.write(pixels)
    end

    tag = chunk(0x2018) do |io|
      le16(io, 1) # one tag
      8.times { io.write_byte(0_u8) }
      le16(io, tag_from)
      le16(io, tag_to)
      io.write_byte(tag_dir.to_u8) # direction
      le16(io, 0)                  # repeat
      6.times { io.write_byte(0_u8) }
      3.times { io.write_byte(0_u8) } # deprecated rgb
      io.write_byte(0_u8)             # extra
      ase_string(io, "walk")
    end

    chunks = IO::Memory.new
    chunks.write(layer); chunks.write(cel); chunks.write(tag)
    chunk_bytes = chunks.to_slice

    frame = IO::Memory.new
    le32(frame, 16 + chunk_bytes.size) # frame size (16-byte frame header + chunks)
    le16(frame, 0xF1FA)                # frame magic
    le16(frame, 3)                     # old chunk count
    le16(frame, 100)                   # duration ms
    le16(frame, 0)                     # reserved (2 bytes)
    le32(frame, 3)                     # new chunk count
    frame.write(chunk_bytes)
    frame_bytes = frame.to_slice

    hdr = IO::Memory.new
    le32(hdr, 128 + frame_bytes.size) # file size
    le16(hdr, 0xA5E0)                 # magic
    le16(hdr, 1)                      # frames
    le16(hdr, width)
    le16(hdr, height)
    le16(hdr, depth) # color depth (bits per pixel)
    le32(hdr, 1)     # flags: layer opacity valid
    le16(hdr, 100)   # speed
    le32(hdr, 0); le32(hdr, 0)
    hdr.write_byte(0_u8) # transparent index
    3.times { hdr.write_byte(0_u8) }
    le16(hdr, 0)                               # num colors
    hdr.write_byte(1_u8); hdr.write_byte(1_u8) # pixel w/h
    le16(hdr, 0); le16(hdr, 0)                 # grid x/y
    le16(hdr, 16); le16(hdr, 16)               # grid w/h
    84.times { hdr.write_byte(0_u8) }          # reserved
    hdr.write(frame_bytes)
    hdr.to_slice
  end

  # --- Free-form documents: `file` assembles frames made of these chunks.

  def layer_chunk(flags : Int32 = 1) : Bytes
    chunk(0x2004) do |io|
      le16(io, flags)
      5.times { le16(io, 0) } # type, child level, default w/h, blend
      io.write_byte(255_u8)   # opacity
      io.write(Bytes.new(3))
      ase_string(io, "L")
    end
  end

  # `type` 0: raw `pixels`; 2: `pixels` is already a zlib stream.
  def cel_chunk(width : Int32, height : Int32, pixels : Bytes, type : Int32 = 0, layer : Int32 = 0) : Bytes
    chunk(0x2005) do |io|
      le16(io, layer); le16(io, 0); le16(io, 0)
      io.write_byte(255_u8)
      le16(io, type)
      io.write(Bytes.new(7))
      le16(io, width); le16(io, height)
      io.write(pixels)
    end
  end

  def link_chunk(frame : Int32) : Bytes
    chunk(0x2005) do |io|
      le16(io, 0); le16(io, 0); le16(io, 0)
      io.write_byte(255_u8)
      le16(io, 1)
      io.write(Bytes.new(7))
      le16(io, frame)
    end
  end

  def frame(chunks : Array(Bytes)) : Bytes
    io = IO::Memory.new
    le32(io, 16 + chunks.sum(&.size))
    le16(io, 0xF1FA)
    le16(io, chunks.size); le16(io, 100); le16(io, 0)
    le32(io, chunks.size)
    chunks.each { |c| io.write(c) }
    io.to_slice
  end

  def file(width : Int32, height : Int32, depth : Int32, frames : Array(Bytes), transparent : Int32 = 0) : Bytes
    io = IO::Memory.new
    le32(io, 128 + frames.sum(&.size))
    le16(io, 0xA5E0)
    le16(io, frames.size); le16(io, width); le16(io, height); le16(io, depth)
    le32(io, 1) # layer opacity valid
    le16(io, 100); le32(io, 0); le32(io, 0)
    io.write_byte(transparent.to_u8)
    io.write(Bytes.new(128 - io.size))
    frames.each { |f| io.write(f) }
    io.to_slice
  end
end
