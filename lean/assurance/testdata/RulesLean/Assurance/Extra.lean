-- Sharing the framework's namespace must not exempt an imported module.
def extraFrameworkValue : Nat := 42

-- Negative.lean replays this proof after defining the same recursion locally.
set_option linter.defProp false in
private def leRec : ∀ m : Nat, 0 ≤ m → True
  | _, .refl => trivial
  | _, .step h => leRec _ h
termination_by structural _ h => h
