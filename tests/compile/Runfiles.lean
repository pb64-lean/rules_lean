def checkCompileTool : IO Unit := do
  let some cmd ← IO.getEnv "COMPILE_TOOL"
    | throw <| IO.userError "missing compile tool"
  unless (← IO.Process.run { cmd }) == "runfiles payload\n" do
    throw <| IO.userError "incorrect compile-tool runfile"

#eval checkCompileTool
