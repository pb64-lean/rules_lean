-- Sharing the framework's namespace must not exempt an imported module.
def extraFrameworkValue : Nat := 42

-- One inline string used to render as a second, independent C entry.
@[extern llvm inline "x|c:standard:lean_uint64_sub" "lean_uint64_add"]
opaque inlineOnly : UInt64 → UInt64 → UInt64

@[extern llvm inline "x" c "lean_uint64_sub" "lean_uint64_add"]
opaque separateC : UInt64 → UInt64 → UInt64

@[extern llvm inline "x\\n\n\x0d\t" "lean_uint64_add"]
opaque controls : UInt64 → UInt64 → UInt64

@[extern "lean_uint64_add"]
opaque simpleSymbol : UInt64 → UInt64 → UInt64

-- Name.toString prints both backends as ?x.y.
@[extern «?x.y» inline "x" "lean_uint64_add"]
opaque oneComponent : UInt64 → UInt64 → UInt64

@[extern «?x».y inline "x" "lean_uint64_add"]
opaque twoComponents : UInt64 → UInt64 → UInt64

-- Negative.lean replays this proof after defining the same recursion locally.
set_option linter.defProp false in
private def leRec : ∀ m : Nat, 0 ≤ m → True
  | _, .refl => trivial
  | _, .step h => leRec _ h
termination_by structural _ h => h
