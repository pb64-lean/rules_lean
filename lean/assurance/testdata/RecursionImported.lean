import Recursion

-- The cached constructor proof hides the let used by the imported scoped instance.
open scoped BoxAt in
partial def importedCtor (n : Nat)
    (y : Seen (Nat.succ n) (@ProvedAt.mk (Nat.succ n) rfl)) :
    BoxAt (Nat.succ n) :=
  importedCtor n y

-- This instance must never explain the unused lets in Recursion.
instance (priority := high + 1) viaBoth
    (i : Nat) [Inhabited Nat] [Inhabited Bool] : ProvedAt i := ⟨rfl⟩

-- Unification in loopFlag must still use the saved instFlagTrue.
instance (priority := high) instFlagFalse : Flag := ⟨false⟩
