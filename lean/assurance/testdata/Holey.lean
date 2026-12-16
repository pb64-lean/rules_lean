import Lean

/-! Deliberate violations for the assurance regression tests. -/

/-- A deliberately unproved statement: `sorryAx` must always fail the audit. -/
theorem oneEqTwo : 1 = 2 := sorry

/-- An axiom outside the default allowed set. -/
axiom mysteryAxiom : True

/-- Depends on a disallowed axiom declared above. -/
theorem viaAxiom : True := mysteryAxiom

-- This private axiom's display name normalizes to the trusted propext.
macro "makeBad" : command => do
  let bad := Lean.mkIdent (← Lean.MonadQuotation.addMacroScope `propext)
  `(
    private axiom $bad : False
    theorem $(Lean.mkIdent `useBad) : False := $bad
  )
makeBad

unsafe def Sneak._unsafe_rec : Nat := 3

def replacement : Nat := 41
@[implemented_by replacement]
opaque dressed : Nat
def dressed._unsafe_rec : Nat := 2

-- A declaration can carry partial safety without an opaque wrapper.
run_meta Lean.addDecl (.defnDecl {
  name := `barePartial, type := Lean.mkConst `Nat, levelParams := []
  value := Lean.mkNatLit 3, safety := .partial, hints := .opaque
})

-- This owner is tagged recursive, but Lean generates no code for it.
noncomputable def realTotal : Nat → Nat
  | 0 => 0
  | n + 1 => realTotal n

-- Even the signature, group and self-reference look like a real companion.
run_meta do
  let name := `realTotal._unsafe_rec
  Lean.addDecl (.mutualDefnDecl [{
    name, type := (← Lean.getConstInfo `realTotal).type, levelParams := []
    value := Lean.mkConst name, safety := .partial, hints := .opaque
  }])

-- All three companions match their owner's type, including the binder name.
-- LCNF has already compiled afterOpaque when we add its companion.
opaque afterOpaque (n : Nat) : Nat

open Lean in
run_meta do
  let nat := mkConst `Nat
  for owner in [`afterOpaque, `explicitBody, `earlierDefault] do
    let name := Compiler.mkUnsafeRecName owner
    addDecl (.mutualDefnDecl [{
      name, type := mkForall `n .default nat nat, levelParams := []
      value := mkLambda `n .default nat (mkApp (mkConst name) (.bvar 0))
      safety := .partial, hints := .opaque
    }])

-- LCNF sees both companions, but only earlierDefault has a partial wrapper's body.
opaque explicitBody (n : Nat) : Nat := 42
opaque earlierDefault (n : Nat) : Nat

partial def partialProd (n : Nat) : Nat × Nat := partialProd n
abbrev N := Nat
partial def Aliased.partialProd (n : N) : Nat × Nat := Aliased.partialProd n

-- Change transparency after compilation, here and in the importing audit.
namespace GlobalAlias
@[instance_reducible] def N := Nat
partial def partialProd (n : N) : Nat × Nat := partialProd n
attribute [irreducible] N
end GlobalAlias

namespace LocalAlias
@[instance_reducible] def N := Nat
partial def partialProd (n : N) : Nat × Nat := partialProd n
end LocalAlias

abbrev I (α : Type) := Inhabited α
structure Box (α : Type) where
  v : α
abbrev Proxy (α : Type) [I α] := Box α
instance [I α] : Inhabited (Proxy α) := ⟨⟨default⟩⟩
partial def boxPartial (n : Nat) : Box Nat := boxPartial n

-- The first component fixes global instances, even for nested pairs.
-- The second uses the parameter's local instance.
structure DerivedBag (α : Type) [I α] where
  a : α
  deriving Inhabited

partial def bothDerived (n : Nat) : DerivedBag Nat × Nat := bothDerived n
partial def nestedDerived (n : Nat) : DerivedBag (Nat × Nat) × Nat := nestedDerived n

structure Bag (α : Type) [I α] where
  a : α
instance [I α] : Inhabited (Bag α) := ⟨⟨default⟩⟩

partial def bothFlat (n : Nat) : Bag Nat × Nat := bothFlat n
partial def both (n : Nat) : Bag (Nat × Nat) × Nat := both n

-- Id wraps both the requested type and the parameter's local instance.
partial def partialId (n : Nat) : Id Nat := partialId n
-- Instance search uses local evidence for the alias and global evidence for Nat.
partial def mixed (n : Id Nat) : Id Nat × Nat := mixed n
@[irreducible] def HardNat := Nat
partial def mixedGlobal (n : HardNat) : HardNat × Nat := mixedGlobal n
@[implicit_reducible] def ImplicitN := Nat
partial def mixedImplicit (n : ImplicitN) : ImplicitN × Nat := mixedImplicit n
partial def partialContainers (n : Nat) : Option Nat × List Nat := partialContainers n
partial def partialNonempty (α : Type) [Nonempty α] (n : Nat) : α × Nat := partialNonempty α n

-- Registering a recursive theorem as an instance does not create a companion.
-- These manual bodies even change the argument, but recurse in the wrong direction.
class Holds (n : Nat) : Prop where
  ok : True

theorem structuralThm : ∀ n, Holds n
  | 0 => ⟨trivial⟩
  | n+1 => ⟨(structuralThm n).ok⟩

set_option allowUnsafeReducibility true in
@[irreducible] theorem measuredThm : ∀ n, Holds n
  | 0 => ⟨trivial⟩
  | n+1 => ⟨(measuredThm n).ok⟩
termination_by n => n
attribute [instance] structuralThm measuredThm

open Lean in
run_meta do
  for owner in [`structuralThm, `measuredThm] do
    let name := Compiler.mkUnsafeRecName owner
    let n := mkBVar 0
    let succ := mkApp (mkConst `Nat.succ) n
    let proof := mkApp2 (mkConst `Holds.ok) succ (mkApp (mkConst name) succ)
    addDecl (.mutualDefnDecl [{
      name, type := (← getConstInfo owner).type, levelParams := []
      value := mkLambda `n .default (mkConst `Nat) (mkApp2 (mkConst `Holds.mk) n proof)
      safety := .partial, hints := .opaque
    }])
