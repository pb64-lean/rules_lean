import x86_64
import Plain
import DottedA

def main : IO Unit := do
  unless aliasValue 40 == 42 do
    throw <| IO.userError "wrong result from the aliased Lake package"
  unless dottedAValue (plainValue 19) == 42 do
    throw <| IO.userError "wrong result from foo and «foo.a»"
