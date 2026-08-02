import UsesProtobuf

/-- Assert; print PASS or report and exit non-zero (failing the bazel test). -/
def check (name : String) (cond : Bool) : IO Unit := do
  if cond then
    IO.println s!"PASS: {name}"
  else
    IO.eprintln s!"FAIL: {name}"
    IO.Process.exit 1

def main : IO Unit := do
  -- Calls into `binary` (the transitive dep) at runtime, exercising transitive linking.
  check "remaining of [1,2,3] = 3" ((remainingAfter [1, 2, 3]).toOption == some 3)
  check "remaining of [] = 0" ((remainingAfter []).toOption == some 0)
  IO.println "All lake_transitive checks passed."
