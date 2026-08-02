-- The Bazel target depends on `@lean_deps//protobuf`; the locked Lake closure
-- also makes its `binary` dependency available here.
import Protobuf
import Binary

open Binary in
/-- Exercise the transitively-required `binary` package at runtime: how many bytes
remain in a fresh decoder over the given input. -/
def remainingAfter (bytes : List UInt8) : Except String Nat :=
  (Get.run remaining ⟨bytes.toArray⟩).toExceptString
