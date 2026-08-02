/-- Demonstrates lean_test's `env` attribute by reading a variable set by the rule. -/
def main : IO Unit := do
  match (← IO.getEnv "LEAN_TEST_GREETING") with
  | some value =>
    if value == "hi-from-bazel" then
      IO.println s!"PASS: LEAN_TEST_GREETING = {value}"
    else
      IO.eprintln s!"FAIL: unexpected LEAN_TEST_GREETING = {value}"
      IO.Process.exit 1
  | none =>
    IO.eprintln "FAIL: LEAN_TEST_GREETING was not set"
    IO.Process.exit 1
