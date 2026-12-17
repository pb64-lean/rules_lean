import Std.Tactic.BVDecide

-- Exercise the release's bundled CaDiCaL during elaboration.
example (x y : BitVec 8) : (x ^^^ y) + ((x &&& y) <<< 1) = x + y := by bv_decide

def main : IO Unit := do
  if Lean.versionString != "4.35.0" then
    throw <| IO.userError s!"expected Lean 4.35.0, got {Lean.versionString}"
