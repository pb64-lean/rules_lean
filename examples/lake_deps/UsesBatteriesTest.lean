import UsesBatteries

/-- Assert; print PASS or report and exit non-zero (failing the bazel test). -/
def check (name : String) (cond : Bool) : IO Unit := do
  if cond then
    IO.println s!"PASS: {name}"
  else
    IO.eprintln s!"FAIL: {name}"
    IO.Process.exit 1

def main : IO Unit := do
  check "lookup 2 = some \"two\"" (lookup 2 == some "two")
  check "lookup 1 = some \"one\"" (lookup 1 == some "one")
  check "lookup 3 = none" (lookup 3 == none)
  IO.println "All lake_deps checks passed."
