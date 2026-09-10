import Legacy
import Modules.Leaf

def main : IO Unit := do
  unless legacyValue + leafValue == 28 do
    throw <| IO.userError "incorrect value from transitive imports"
