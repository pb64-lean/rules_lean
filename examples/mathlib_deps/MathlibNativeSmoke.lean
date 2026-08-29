import Mathlib.Data.Nat.Factorial.Basic

def main : IO Unit := do
  let actual := Nat.factorial 10
  if actual == 3628800 then
    IO.println "PASS: Nat.factorial 10 = 3628800"
  else
    IO.eprintln s!"FAIL: Nat.factorial 10 = {actual}, expected 3628800"
    IO.Process.exit 1
