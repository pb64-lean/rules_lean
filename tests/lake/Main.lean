import My_Lib

def main : IO Unit := do
  unless fooValue 39 == 42 do
    throw <| IO.userError "wrong result from the transitive Lake dependency"
