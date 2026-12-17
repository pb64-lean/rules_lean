import Runfiles

#eval checkCompileTool

def main : IO Unit := do
  unless (← IO.FS.readFile "tests/compile/payload.txt") == "runfiles payload\n" do
    throw <| IO.userError "incorrect library data runfile"
