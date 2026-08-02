import Hello

/-- Assert equality: print PASS, or report and exit non-zero (failing the test). -/
def expectEq [BEq α] [ToString α] (name : String) (actual expected : α) : IO Unit := do
  if actual == expected then
    IO.println s!"PASS: {name}"
  else
    IO.eprintln s!"FAIL: {name}: expected '{expected}', got '{actual}'"
    IO.Process.exit 1

def main : IO Unit := do
  expectEq "hello constant" hello "Hello from rules_lean"
  expectEq "greet Alice" (greet "Alice") "Hello, Alice!"
  expectEq "greet Bazel" (greet "Bazel") "Hello, Bazel!"
  IO.println "All HelloTest checks passed."
