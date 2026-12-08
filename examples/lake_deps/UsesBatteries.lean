import Batteries.Recycling.RBTree.Basic

open RBTree

/-- A small map built with Batteries' `RBMap`, exercising an external Lake dependency. -/
def smallMap : RBMap Nat String compare :=
  (RBMap.empty.insert 1 "one").insert 2 "two"

def lookup (k : Nat) : Option String := smallMap.find? k
