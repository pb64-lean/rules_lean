import Lean.Environment

open Lean

/-- Follow the imports recorded in each .olean without loading private data,
    running module initializers, or constructing an environment for all of Mathlib. -/
def main (roots : List String) : IO Unit := do
  let mut pending := roots.map String.toName
  let mut visited : NameHashSet := {}
  while let mod :: rest := pending do
    pending := rest
    if visited.contains mod then continue
    visited := visited.insert mod
    let (data, _) ← readModuleData (← findOLean mod)
    for dep in data.imports do
      pending := dep.module :: pending
