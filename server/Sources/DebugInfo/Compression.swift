import Budget
import CZlib
import libzstd

/// Checked before allocating, for one section and for a file's together, as a file from outside may claim any size; no
/// app's debug sections seen come near it.
let maxInflatedSectionBytes = 1 << 30

enum SectionCompression {
  case zlib
  case zstd
}

/// Draws the inflated bytes before they are allocated.
func inflate(
  _ compressed: ArraySlice<UInt8>, _ compression: SectionCompression, size: UInt64,
  budget: inout WorkBudget
) throws(ParseError) -> [UInt8] {
  guard size <= UInt64(maxInflatedSectionBytes) else {
    throw ParseError("compressed section claims \(size) bytes, past \(maxInflatedSectionBytes)")
  }
  let count = Int(size)
  try budget.draw(bytes: count)
  if count == 0 {
    return []
  }
  var out = [UInt8](repeating: 0, count: count)
  let compressedCount = compressed.count
  let inflated: Int? = compressed.withUnsafeBufferPointer { source in
    out.withUnsafeMutableBufferPointer { destination in
      switch compression {
      case .zlib:
        var length = uLongf(count)
        let status = unsafe uncompress(
          destination.baseAddress, &length, source.baseAddress, uLong(compressedCount))
        return status == Z_OK ? Int(length) : nil
      case .zstd:
        let length = unsafe ZSTD_decompress(
          destination.baseAddress, count, source.baseAddress, compressedCount)
        return ZSTD_isError(length) == 0 ? length : nil
      }
    }
  }
  guard let inflated else {
    throw ParseError("compressed section does not inflate (\(compression))")
  }
  guard inflated == count else {
    throw ParseError(
      "compressed section inflates to \(inflated) bytes, not the \(count) its header says")
  }
  return out
}
