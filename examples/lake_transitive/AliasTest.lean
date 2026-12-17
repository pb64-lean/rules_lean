import Binary

open Binary

def main : IO Unit := do
  let result := (Get.run remaining ⟨#[1, 2, 3]⟩).toExceptString
  unless result.toOption == some 3 do
    throw <| IO.userError "wrong result from «foo.bar»"
