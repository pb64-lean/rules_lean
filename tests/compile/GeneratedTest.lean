import Generated.Legacy

def main : IO Unit := do
  unless generatedValue == 16 do
    throw <| IO.userError "incorrect value from generated imports"
