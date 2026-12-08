def main : IO Unit := do
  if Lean.versionString != "4.35.0" then
    throw <| IO.userError s!"expected Lean 4.35.0, got {Lean.versionString}"
