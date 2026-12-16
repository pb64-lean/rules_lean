import Lean

/-! Exact inventories for generated and independently declared recursive implementations. -/

opaque zeroNat : Nat := 42
def plainTotal (n : Nat) : Nat := n
opaque defaultFn (_ : Nat) : Nat
-- Even a matching default stub stays opaque when its companion is added later.
opaque earlierExplicit (n : Nat) : Nat := default
noncomputable opaque noCode (_ : Nat) : Nat := default

-- Lean tags recursive theorems but does not generate companions for them.
theorem recursiveTheorem : Nat → True
  | 0 => trivial
  | n+1 => recursiveTheorem n

-- All have a singleton group and a self-call. The arrow types match up to binder names.
-- Declare some before the owner: the compiler can then pick up the existing
-- name when compiling an ordinary opaque, or resolve it in implemented_by.
run_meta do
  let nat := Lean.mkConst `Nat
  let fn ← Lean.mkArrow nat nat
  let proof := (← Lean.getConstInfo `recursiveTheorem).type
  for (owner, type) in [(`zeroNat, nat), (`Routed.zeroNat, nat), (`plainTotal, fn),
      (`defaultFn, fn), (`noCode, fn), (`earlierFn, fn), (`earlierArrow, fn),
      (`earlierDefault, fn), (`earlierExplicit, Lean.mkForall `n .default nat nat),
      (`recursiveTheorem, proof)] do
    let name := Lean.Compiler.mkUnsafeRecName owner
    let value := if type.isForall then
      Lean.mkLambda `n .default nat (Lean.mkApp (Lean.mkConst name) (.bvar 0))
    else Lean.mkConst name
    Lean.addDecl (.mutualDefnDecl [{
      name, type, levelParams := [], value, safety := .partial, hints := .opaque
    }])

namespace Routed
@[implemented_by zeroNat._unsafe_rec]
opaque zeroNat : Nat := 42
end Routed

opaque earlierFn (_ : Nat) : Nat := 42
opaque earlierArrow : Nat → Nat
-- The anonymous binder differs from the one constructed by mkArrow.
opaque earlierDefault (_ : Nat) : Nat

-- Like List.mapMonoM, both of these still get generated companions.
@[implemented_by plainTotal]
def totalOverride : Nat → Nat
  | 0 => 0
  | n+1 => totalOverride n

@[implemented_by plainTotal]
partial def partialOverride (n : Nat) : Nat := partialOverride n

opaque totalOpaque (n : Nat) : Nat := match n with
  | 0 => 0
  | n+1 => totalOpaque n

-- Proofs have no saved equation info. Type formers have no executable code.
set_option linter.defProp false in
def recursiveProof : ∀ n : Nat, n = n
  | 0 => rfl
  | n+1 => congrArg Nat.succ (recursiveProof n)

-- Recursion on an inductive predicate generates a new matcher for the proof.
set_option linter.defProp false in
def leRec : ∀ m : Nat, 0 ≤ m → True
  | _, .refl => trivial
  | _, .step h => leRec _ h
termination_by structural _ h => h

class ProvedAt (n : Nat) : Prop where
  proof : n = n

instance recursiveInstance : ∀ n, ProvedAt n
  | 0 => ⟨rfl⟩
  | n+1 => ⟨congrArg Nat.succ (recursiveInstance n).proof⟩

-- The importing audit does not open this namespace.
namespace Scoped
scoped instance genuine : ∀ n, ProvedAt n
  | 0 => ⟨rfl⟩
  | n+1 => ⟨congrArg Nat.succ (genuine n).proof⟩

@[semireducible] scoped instance measured (n : Nat) : ProvedAt n := match n with
  | 0 => ⟨rfl⟩
  | k+1 => ⟨congrArg Nat.succ (measured k).proof⟩
termination_by n
end Scoped

set_option allowUnsafeReducibility true in
@[irreducible] theorem thm : ∀ n, ProvedAt n
  | 0 => ⟨rfl⟩
  | n+1 => ⟨congrArg Nat.succ (thm n).proof⟩
termination_by n => n
attribute [instance] thm

-- Both arguments decrease. The generated proof recurses on the second.
class Good (n m : Nat) : Prop where
  ok : True

instance pair : ∀ n m, Good n m
  | 0, _ => ⟨trivial⟩
  | _, 0 => ⟨trivial⟩
  | n+1, m+1 => ⟨(pair n m).ok⟩
termination_by structural _n m => m

-- Non-Nat measure and a local proof that WF preprocessing turns into a have.
instance pairMeasured (n m : Nat) : Good n m :=
  if h : n > 0 then
    let prev := pairMeasured (n - 1) (m + 1)
    ⟨prev.ok⟩
  else ⟨trivial⟩
termination_by (n, m)
decreasing_by exact Prod.Lex.left _ _ (Nat.sub_lt h (by decide))

-- Lean compiles goDown's original recursion, leaving the packed helper alone.
set_option linter.defProp false in
def goDown (n m : Nat) : True :=
  if h : n > 0 then goDown (n - 1) (m + 1) else trivial
termination_by n
decreasing_by exact Nat.sub_lt h (by decide)

run_meta do
  for owner in [`goDown._unary, `thm] do
    let name := Lean.Compiler.mkUnsafeRecName owner
    let type := (← Lean.getConstInfo owner).type
    let value := Lean.mkLambda `x .default type.bindingDomain! (Lean.mkApp (Lean.mkConst name) (.bvar 0))
    Lean.addDecl (.mutualDefnDecl [{
      name, type, levelParams := [], value, safety := .partial, hints := .opaque
    }])

-- The elaborator cleans up the let in the owner's type only.
def recursiveProp : (let α := Nat; α) → Prop
  | 0 => True
  | n+1 => recursiveProp n

partial def partialProp (n : Nat) : Prop := partialProp n

-- Later transparency changes must preserve the source names, including
-- when the compiler erased the declaration as a type former or proof.
def Endo (α : Type u) := α → α
partial def endless : Endo Nat := fun n => endless n
attribute [irreducible] Endo

def Predicate := Nat → Prop
partial def endlessPred : Predicate := fun n => endlessPred n
attribute [irreducible] Predicate

def ProofSort := Prop
def Claim : ProofSort := True
set_option linter.defProp false in
def recClaim : Nat → Claim
  | 0 => trivial
  | k+1 => recClaim k

namespace OpaqueProof
opaque recClaim (n : Nat) : Claim := match n with
  | 0 => trivial
  | k+1 => recClaim k
end OpaqueProof

-- Lean abstracts the nested proof in the saved equation body.
theorem auxClaim (_ : Nat) : Claim := trivial
def keep (_ : Claim) (n : Nat) := n
def withProof : Nat → Nat
  | 0 => 0
  | n+1 => keep (auxClaim (n+1)) (withProof n)

instance : Inhabited Claim := ⟨trivial⟩
partial def endlessProof (n : Nat) : Claim := endlessProof n
set_option linter.defProp false in
def fixedProof (n : Nat) : Claim := fixedProof (n+1)
partial_fixpoint

-- Lean simplifies these wrappers in Order.fix but keeps them in the companion.
set_option linter.defProp false in
def proofC (n : Nat) : True := show True from proofC n
partial_fixpoint

set_option linter.defProp false in
def proofLambda (n : Nat) : True := (fun h : True => h) (proofLambda n)
partial_fixpoint
attribute [irreducible] ProofSort Claim

-- Code generation fails on the companion, leaving the wrapper in place.
noncomputable section
partial def partialNoCode (n : Nat) : Nat :=
  if n == 0 then noCode n else partialNoCode (n-1)
end

def byMeasure (n : Nat) : Nat :=
  if h : n > 0 then byMeasure (n-1) else 0
termination_by n

mutual
  def evenStep : Nat → Bool
    | 0 => true
    | n+1 => oddStep n
  def oddStep : Nat → Bool
    | 0 => false
    | n+1 => evenStep n
end

def fixed (n : Nat) : Option Nat := fixed (n+1)
partial_fixpoint
