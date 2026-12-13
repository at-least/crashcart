import CZlib

/// Why a gzip body was refused.
enum GunzipFailure: Error, Equatable {
  case notGzip(String)
  case pastLimit
}

/// Inflates a gzip stream with the system's zlib, refusing one that inflates past `limit` bytes.
func gunzip(_ compressed: [UInt8], limit: Int) throws(GunzipFailure) -> [UInt8] {
  var stream = unsafe z_stream()
  // 16 + MAX_WBITS: a gzip header and trailer around the deflate stream
  guard
    unsafe inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
      == Z_OK
  else { throw .notGzip("zlib did not start") }
  defer { unsafe inflateEnd(&stream) }
  var output: [UInt8] = []
  var chunk = [UInt8](repeating: 0, count: 64 << 10)
  var input = compressed
  return try input.withUnsafeMutableBufferPointer { source throws(GunzipFailure) -> [UInt8] in
    unsafe stream.next_in = source.baseAddress
    unsafe stream.avail_in = UInt32(source.count)
    while true {
      let status = chunk.withUnsafeMutableBufferPointer { target in
        unsafe stream.next_out = target.baseAddress
        unsafe stream.avail_out = UInt32(target.count)
        return unsafe inflate(&stream, Z_NO_FLUSH)
      }
      let produced = unsafe chunk.count - Int(stream.avail_out)
      guard output.count + produced <= limit else { throw .pastLimit }
      output.append(contentsOf: chunk[..<produced])
      switch status {
      case Z_STREAM_END:
        return output
      case Z_OK:
        continue
      case Z_BUF_ERROR where unsafe stream.avail_in == 0:
        throw .notGzip("the gzip stream ends early")
      default:
        throw unsafe .notGzip(
          stream.msg.map { unsafe String(cString: $0) } ?? "zlib status \(status)")
      }
    }
  }
}
