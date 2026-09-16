import Unicode.Main

def main : IO Unit := do
  unless unicodeAnswer == 42 do throw <| IO.userError "incorrect Unicode import order"
