import Foundation

/// Foundation's JSON decoder represents a Boolean as a signed-char NSNumber.
/// Swift's conditional casts also accept numeric 0/1 as Bool, so checking the
/// representation matters for both measured zeroes and optional counters.
func isBoolean(_ number: NSNumber) -> Bool {
  number.objCType.pointee == 99  // "c"
}
