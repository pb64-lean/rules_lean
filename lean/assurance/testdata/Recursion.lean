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
  let optionNat := Lean.mkApp (Lean.mkConst `Option [.zero]) nat
  let fn ← Lean.mkArrow nat nat
  let proof := (← Lean.getConstInfo `recursiveTheorem).type
  for (owner, type) in [(`zeroNat, nat), (`Routed.zeroNat, nat), (`plainTotal, fn),
      (`defaultFn, fn), (`noCode, fn), (`earlierFn, fn), (`earlierArrow, fn),
      (`earlierDefault, fn), (`earlierExplicit, Lean.mkForall `n .default nat nat),
      (`earlierLiteral, Lean.mkForall `n .default nat nat),
      (`earlierWitness, Lean.mkForall `n .default nat nat),
      (`unshared, Lean.mkForall `n .default nat optionNat),
      (`Expired.earlierWitness, Lean.mkForall `n .default nat nat),
      (`External.earlierWitness, Lean.mkForall `n .default nat nat),
      (`Registered.earlierWitness, Lean.mkForall `n .default nat nat),
      (`Routed.earlierWitness, Lean.mkForall `n .default nat nat),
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
opaque earlierLiteral (n : Nat) : Nat := @Inhabited.default Nat ⟨n + 7⟩
-- Instance search cannot infer n from the result of custom.
@[instance_reducible] def custom (n : Nat) : Inhabited Nat := ⟨n + 7⟩
opaque earlierWitness (n : Nat) : Nat := @Inhabited.default Nat (custom n)
opaque earlierArrow : Nat → Nat
-- The anonymous binder differs from the one constructed by mkArrow.
opaque earlierDefault (_ : Nat) : Nat
-- The exact type and the pre-existing implementation match a partial wrapper.
opaque unshared (n : Nat) : Option Nat

-- Both Expired and Registered use alt where mkInhabitantFor would use n.
namespace Expired
local instance (priority := high) alt : Inhabited Nat := ⟨7⟩
opaque earlierWitness (n : Nat) : Nat
end Expired

namespace External
@[extern "lean_nat_pred"] opaque earlierWitness (n : Nat) : Nat
end External

-- Both overrides get companions. Only the total one has a recursion tag.
@[implemented_by plainTotal]
def totalOverride : Nat → Nat
  | 0 => 0
  | n+1 => totalOverride n

@[implemented_by plainTotal]
partial def partialOverride (n : Nat) : Nat := partialOverride n

namespace Deprecated
@[deprecated "retired" (since := "2026-01-01")] partial def spin (n : Nat) : Nat := spin n
end Deprecated

-- Only the recursive helpers are opaque wrappers. Their callers are definitions.
partial def f (n : Nat) : Nat :=
  let rec go (m : Nat) : Nat := go m
  go n

namespace FinalWhere
partial def f (n : Nat) : Nat := go n
where
  go (m : Nat) : Nat := go m
end FinalWhere

partial def chain (n : Nat) : Nat := go n
where
  go (m : Nat) : Nat := spin m
  spin (k : Nat) : Nat := spin k

partial def nested (n : Nat) : Nat :=
  let rec go (m : Nat) : Nat :=
    let rec inner (k : Nat) : Nat := inner k
    inner m
  go n

-- Only the two private _unsafe_rec companions refer to each other.
private partial def mutualHelper (n : Nat) : Nat :=
  let rec go (m : Nat) : Nat := mutualHelper m
  go n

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

-- The cached binder proof replays on its own, but cannot account for the
-- generated Inhabited Nat let. The audit must leave this pair separate.
section
structure Seen (i : Nat) (_h : ProvedAt i) where
  val : Nat

structure BoxAt (i : Nat) where
  val : Nat

local instance (priority := high) preferred
    (i : Nat) [Inhabited Nat] : ProvedAt i := ⟨rfl⟩

-- Generate the same hidden let in replayableCtor and importedCtor.
namespace BoxAt
attribute [scoped instance high] preferred
end BoxAt

instance (i : Nat) [ProvedAt i] : Inhabited (BoxAt i) := ⟨⟨0⟩⟩

partial def replayable (n : Nat)
    (y : Seen (Nat.succ n) (recursiveInstance (Nat.succ n))) :
    BoxAt (Nat.succ n) :=
  replayable n y
end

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

-- The partial stub and companion keep the original lets in both positions.
partial def letBoth (n : (let A := Nat; A)) : (let B := Nat; B) := letBoth n

-- Lean abstracts the nested proof in the stub's result and generated instance types.
theorem wrapProof (h : True) : True := h
structure Tag (h : True) where
  val : Nat

partial def proofResult (n : Nat) : Option (Tag (wrapProof (wrapProof True.intro))) :=
  proofResult n
partial def proofParam (x : Tag (wrapProof (wrapProof True.intro))) : Tag True.intro :=
  proofParam x

-- The Nonempty prerequisite is abstracted inside the Inhabited instance.
-- Its auxiliary proof inlines the generated Inhabited α let.
structure ProofBox (α : Type) where
  val : Nat

instance {α : Type} [Nonempty (α × α)] : Inhabited (ProofBox α) := ⟨⟨0⟩⟩

-- Lean visits y's domain first and reuses its proof for the instance prerequisite.
-- Both cached wrappers must stay opaque, even when the goal is an alias.
structure Marker (α : Type) (h : Nonempty (α × α)) where
  val : Nat

partial def cachedProof {α : Type} (x : α)
    (y : Marker α (@Nonempty.intro (α × α) (x, x))) :
    ProofBox α :=
  cachedProof x y

-- The synthesized proof still has type Nonempty (α × α) when the goal is an alias.
abbrev BothNE (α : Type) := Nonempty (α × α)

structure AliasBox (α : Type) where
  val : Nat

instance {α : Type} [BothNE α] : Inhabited (AliasBox α) := ⟨⟨0⟩⟩

partial def cachedProofAlias {α : Type} (x : α)
    (y : Marker α (@Nonempty.intro (α × α) (x, x))) :
    AliasBox α :=
  cachedProofAlias x y

-- Only the abstracted proof's type would supply the missing index i.
@[instance_reducible]
def selected (i : Nat) [ProvedAt i] : Inhabited Prop := ⟨i = 7⟩
opaque proofIndex (n : Nat) : Prop :=
  @Inhabited.default Prop
    (@selected (Nat.succ n) (recursiveInstance (Nat.succ n)))

-- After proofIndex has reused replayable's proof, let replayableCtor cache
-- its own binder proof. Keep nestedProof on the uncached path as well.
open Lean in
run_meta do
  for name in [`replayable._proof_1, `cachedProof._proof_1] do
    let thm ← getConstInfo name
    modifyEnv fun env => Meta.auxLemmasExt.modifyState env fun cache =>
      { lemmas := cache.lemmas.erase { type := thm.type, isPrivate := !env.isExporting, defeq := false } }

-- Direct replay cannot infer the constructor's explicit equality argument.
open scoped BoxAt in
partial def replayableCtor (n : Nat)
    (y : Seen (Nat.succ n) (@ProvedAt.mk (Nat.succ n) rfl)) :
    BoxAt (Nat.succ n) :=
  replayableCtor n y

-- These regressions require the witness to reuse the binder's proof while
-- retaining a let that no longer appears in the witness.
open Lean in
run_meta do
  for (owner, head) in [(`replayable, `recursiveInstance), (`replayableCtor, `ProvedAt.mk),
      (`cachedProof, `Nonempty.intro), (`cachedProofAlias, `Nonempty.intro)] do
    let .opaqueInfo o ← getConstInfo owner | throwError "expected partial wrapper {owner}"
    Meta.lambdaTelescope o.value fun xs stub => Meta.letTelescope stub fun insts body => do
      let proof := body.appArg!.appArg!
      let .const name _ := proof.getAppFn | throwError "missing auxiliary proof in {owner}"
      let .thmInfo thm ← getConstInfo name | throwError "expected theorem {name}"
      unless insts.size == 1 && !body.containsFVar insts[0]!.fvarId! &&
          proof == (← Meta.inferType xs.back!).appArg! && thm.value.getLambdaBody.isAppOf head do
        throwError "{owner} did not reuse the binder proof from {head}"

partial def nestedProof {α : Type} (x : α) : ProofBox α := nestedProof x

-- Lean abstracts the nested proof inside the prerequisite's inferred type too.
instance {h : True} : Nonempty (Tag h) := ⟨⟨0⟩⟩

structure DeepBox (α : Type) where
  val : Nat

instance {α : Type}
    [Nonempty (Tag (wrapProof (wrapProof True.intro)) × α)] :
    Inhabited (DeepBox α) := ⟨⟨0⟩⟩

partial def deepProof {α : Type} (x : α) : DeepBox α :=
  deepProof x

partial def partialProp (n : Nat) : Prop := partialProp n
section
local instance (priority := high) localProp : Inhabited Prop := ⟨True⟩
partial def partialLocalProp (n : Nat) : Prop := partialLocalProp n
end
-- The audit must check the original instance even when fresh synthesis
-- would now choose a different inhabitant for this code-free wrapper.
instance (priority := high) later : Inhabited Prop := ⟨False⟩

namespace Scoped
-- This registration is still visible when the audit runs outside Scoped.
scoped instance (priority := high + 1) : Inhabited Prop := ⟨True⟩
partial def partialProp (n : Nat) : Prop := partialProp n
end Scoped

-- Fresh synthesis would now use Inhabited instead of the saved Nonempty proof.
inductive Token where
  | first | second
instance : Nonempty Token := ⟨.first⟩
partial def partialToken (n : Nat) : Token := partialToken n
instance : Inhabited Token := ⟨.second⟩

-- The section-local instance is gone by the time the audit imports this file.
inductive LocalToken where
  | first | second
section
local instance localToken : Inhabited LocalToken := ⟨.first⟩
partial def partialLocalToken (n : Nat) : LocalToken := partialLocalToken n
end
instance : Inhabited LocalToken := ⟨.second⟩

-- These type formers have no executable LCNF. Neither a constructor with
-- an explicit predicate nor an unconstrained argument is a synthesized instance.
opaque afterPred (n : Nat) : Prop := @Inhabited.default Prop ⟨n = 7⟩
opaque afterAppliedPred (n : Nat) (k : Inhabited Nat → Inhabited Prop) : Prop :=
  @Inhabited.default Prop (k (custom n))
-- AsProp drops i, so matching Inhabited Prop cannot determine custom n.
def AsProp (_ : Inhabited Nat) := Prop
opaque afterImplicitPred (n : Nat) [k : (i : Inhabited Nat) → Inhabited (AsProp i)] : Prop :=
  @Inhabited.default Prop (k (custom n))

-- The prerequisite mentions n, but EraseIndex discards it, so synthesis cannot infer n.
abbrev EraseIndex (_ : Nat) := Prop
@[instance_reducible]
def witness (n : Nat) [Inhabited (EraseIndex n)] : Inhabited Prop := ⟨n = 7⟩
opaque hidden (n : Nat) : Prop := @Inhabited.default Prop (@witness n later)

-- A generated instance for p would use Prop, so it could not supply the index n.
opaque hiddenLet (n : Nat) (p : Prop) : Prop :=
  let inst : Inhabited (EraseIndex n) := @Inhabited.mk (EraseIndex n) p
  @Inhabited.default Prop (@witness n inst)

-- Both parameters provide Inhabited Prop. Lean prefers the later one.
opaque skipped (p q : Prop) : Prop :=
  let inst : Inhabited Prop := @Inhabited.mk Prop p
  @Inhabited.default Prop inst

-- Lean tries Inhabited before Nonempty.
opaque bypass [i : Inhabited Prop] [h : Nonempty Prop] : Prop :=
  @Classical.ofNonempty Prop h

-- Synthesis succeeds before Lean needs to unfold EraseIndex.
opaque skippedIndex (n : Nat) [i : Inhabited (EraseIndex n)] [j : Inhabited Prop] : EraseIndex n :=
  @Inhabited.default Prop j

-- Only the let name differs from the one generated by mkInhabitantFor.
opaque renamedLet (p : Prop) : Prop :=
  let userInst : Inhabited Prop := @Inhabited.mk Prop p
  @Inhabited.default Prop userInst

-- Only the saved lambda domain differs from the generated telescope.
opaque hiddenBinder : (n : Nat) → (p : Prop) → Prop :=
  fun (n : Nat) (p : EraseIndex n) =>
    let inst : Inhabited Prop := @Inhabited.mk Prop p
    @Inhabited.default Prop inst

-- Keep the binder name identical so only the inline proof's domain differs.
set_option checkBinderAnnotations false in
opaque hiddenQuantified (n : Nat)
    [p : ProvedAt n]
    [k : ∀ [∀ _x : Prop, ProvedAt n], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k (fun _x : EraseIndex n => p))

-- Synthesis keeps the Prop binder but eta-reduces the Nat binder to give fun _ => p.
set_option checkBinderAnnotations false in
partial def etaQuantified
    [p : ∀ n : Nat, ProvedAt n]
    [k : ∀ [∀ _ : Prop, ∀ n : Nat, ProvedAt n], Inhabited Prop] : Prop :=
  @etaQuantified p k

-- Only the body's explicit type argument supplies n. The declared result is Prop.
@[instance_reducible]
def indexedWitness (n : Nat) : Inhabited (EraseIndex n) := ⟨n = 7⟩
opaque hiddenGoal (n : Nat) : Prop :=
  @Inhabited.default (EraseIndex n) (indexedWitness n)

-- mkInhabitantFor would drop this unused instance.
set_option linter.unusedVariables false in
opaque padded (n : Nat) : Prop :=
  let inst : Inhabited Nat := @Inhabited.mk Nat n
  @Inhabited.default Prop later

-- Expanding either user theorem would appear to account for the unused let.
-- Only the second application even has distinct captured arguments.
theorem viaNat [i : Inhabited Nat] : Nonempty Prop :=
  ⟨i.default = 0⟩

-- A saved let cannot occur in the result type, even inside a proof argument.
def IgnoreProof (_ : Nonempty Prop) : Type := Prop
theorem known : Nonempty Prop := ⟨True⟩

-- Nested proof abstraction leaves the atomic proof p unchanged.
opaque swappedProof (p q : Nonempty Prop)
    [i : Inhabited (IgnoreProof p)] : IgnoreProof p :=
  @Inhabited.default (IgnoreProof q) i

-- Only the saved value gets an abstracted proof in its binder domain.
opaque changedDomain (x : Tag (wrapProof (wrapProof True.intro))) : Prop :=
  @Inhabited.default Prop later

open Lean in
run_meta do
  let .opaqueInfo owner ← getConstInfo `changedDomain | throwError "expected opaque changedDomain"
  let name := Compiler.mkUnsafeRecName owner.name
  let type := owner.type.updateForallE! owner.value.bindingDomain! owner.type.bindingBody!
  if type.equal owner.type then throwError "expected an abstracted domain in changedDomain"
  let value ← Meta.forallTelescope type fun xs _ => Meta.mkLambdaFVars xs (mkAppN (mkConst name) xs)
  addDecl (.mutualDefnDecl [{
    name, type, value, levelParams := [], safety := .partial, hints := .opaque
  }])

def ReflTag (p : True) (_ : p = p) := Tag p
theorem t (_ : Sort w) : True := True.intro

-- Replaying the declared domain gives Tag q. Lean leaves the atomic proof q
-- intact, so it cannot produce the expanded Tag p in the saved lambda.
open Lean in
run_meta do
  let wrap := mkConst ``wrapProof
  let p := mkApp wrap (mkApp wrap (mkConst ``True.intro))
  let q ← Meta.abstractProof p (cache := false)
  let tag := mkApp (mkConst ``Tag)
  let type := mkForall `x .default (tag q) (mkSort .zero)
  let value := mkLambda `x .default (tag p) (← Meta.mkDefault (mkSort .zero))
  addDecl (.opaqueDecl { name := `reverseDomain, type, value, levelParams := [], isUnsafe := false })

  -- Both domains start with the same proof. Once it becomes q, the other
  -- occurrence must also become q, regardless of which domain changes first.
  let r ← Meta.abstractProof p (cache := false)
  if q.equal r then throwError "expected distinct auxiliary proofs"
  let type := mkForall `x .default (tag p) (mkForall `y .default (tag p) (mkSort .zero))
  let body := mkApp2 (mkConst ``Inhabited.default [.one]) (mkSort .zero) (mkConst ``later)
  for (name, a, b) in [(`domainDistinct, q, r), (`domainLeftOnly, q, p),
      (`domainRightOnly, p, q), (`domainShared, q, q)] do
    let value := mkLambda `x .default (tag a) (mkLambda `y .default (tag b) body)
    addDecl (.opaqueDecl { name, type, value, levelParams := [], isUnsafe := false })

  -- The middle proof replaces the polymorphic cache entry for True. Replay
  -- generates distinct theorems at u and v, but the saved lambdas reuse q.
  let u := mkLevelParam `u
  let v := mkLevelParam `v
  let proofAt (l : Level) := mkApp wrap (mkApp (mkConst ``t [l.succ]) (mkSort l))
  let qu ← Meta.abstractProof (proofAt u) (cache := false)
  let qv := mkConst qu.constName! [v]
  let type := mkForall `x .default (tag (proofAt u)) (mkForall `y .default (tag p)
    (mkForall `z .default (tag (proofAt v)) (mkSort .zero)))
  let value := mkLambda `x .default (tag qu) (mkLambda `y .default (tag r)
    (mkLambda `z .default (tag qv) body))
  addDecl (.opaqueDecl { name := `domainMergedAux, type, value, levelParams := [`u, `v], isUnsafe := false })

  -- The two metadata maps agree as maps, but the kernel compares entry order.
  let d : MData := ⟨[(`a, .ofNat 1), (`b, .ofNat 2)]⟩
  let dRev : MData := ⟨d.entries.reverse⟩
  let domain (md : MData) := mkApp (mkConst ``Option [.zero]) (.mdata md (mkConst ``Nat))
  let type := mkForall `x .default (domain d) (mkSort .zero)
  let value := mkLambda `x .default (domain dRev) body
  addDecl (.opaqueDecl { name := `domainMetadataOrder, type, value, levelParams := [], isUnsafe := false })

  -- Lean must abstract Eq.refl p as well as p, even when refl is unchanged.
  let refl ← Meta.mkEqRefl p
  let reflTag := mkApp2 (mkConst ``ReflTag)
  let type := mkForall `x .default (reflTag p refl) (mkSort .zero)
  let value := mkLambda `x .default (reflTag q refl) body
  addDecl (.opaqueDecl { name := `domainInlineRefl, type, value, levelParams := [], isUnsafe := false })

  -- The proofs differ, but both have type True. Lean reuses q for p' too.
  let p' := mkApp wrap p
  let r ← Meta.abstractProof p' (cache := false)
  if q.equal r then throwError "expected separate proofs of True"
  let type := mkForall `x .default (tag p) (mkForall `y .default (tag p') (mkSort .zero))
  let value := mkLambda `x .default (tag q) (mkLambda `y .default (tag r) body)
  addDecl (.opaqueDecl { name := `domainSplitCache, type, value, levelParams := [], isUnsafe := false })

  -- The inferred type of Eq.refl p visits p again before closing over h.
  Meta.withLocalDeclD `h (mkConst ``True) fun h => do
    let p := mkApp wrap (mkApp wrap h)
    let q ← Meta.abstractProof p (cache := false)
    let r ← Meta.abstractProof p (cache := false)
    let refl ← Meta.mkEqRefl p
    let tag := mkApp2 (mkConst ``ReflTag)
    let type ← Meta.mkForallFVars #[h] (mkForall `x .default (tag p refl) (mkSort .zero))
    for (name, a) in [(`domainNestedDistinct, r), (`domainNestedShared, q)] do
      let aux ← Meta.abstractProof refl (cache := false) (postprocessType := fun _ => Meta.mkEq a a)
      let value ← Meta.mkLambdaFVars #[h] (mkLambda `x .default (tag q aux) body)
      addDecl (.opaqueDecl { name, type, value, levelParams := [], isUnsafe := false })

opaque paddedType (n : Nat) : IgnoreProof known :=
  let inst : Inhabited Nat := @Inhabited.mk Nat n
  @Inhabited.default (IgnoreProof (@viaNat inst)) later

theorem ordinary (n _k : Nat) : Nonempty Prop :=
  @viaNat (@Inhabited.mk Nat n)

theorem ordinary1 (n : Nat) : Nonempty Prop :=
  @viaNat (@Inhabited.mk Nat n)

set_option linter.unusedVariables false in
opaque paddedProof (n : Nat) : Prop :=
  let inst : Inhabited Nat := @Inhabited.mk Nat n
  @Classical.ofNonempty Prop (ordinary n n)

set_option linter.unusedVariables false in
opaque paddedProof1 (n : Nat) : Prop :=
  let inst : Inhabited Nat := @Inhabited.mk Nat n
  @Classical.ofNonempty Prop (ordinary1 n)

-- Lean abstracts the inline constructor application, but would leave @viaNat inst alone.
set_option linter.unusedVariables false in
opaque paddedInline (n : Nat) : Prop :=
  let inst : Inhabited Nat := @Inhabited.mk Nat n
  @Classical.ofNonempty Prop (@viaNat (@Inhabited.mk Nat n))

-- Disabling binder checks lets a non-class argument masquerade as a prerequisite.
set_option checkBinderAnnotations false in
@[instance_reducible]
def bogus [b : Bool] : Inhabited Prop := ⟨b = true⟩
opaque disguised (n : Nat) : Prop := @Inhabited.default Prop (@bogus true)

-- Only specializing α makes the result a class. Lean cannot register chooseAny.
def chooseAny {α : Type} [i : Inhabited α] : α := i.default

opaque disguisedResult [i : Inhabited (Inhabited Prop)] : Prop :=
  @Inhabited.default Prop (@chooseAny (Inhabited Prop) i)

-- Opening a quantified prerequisite does not make its binder a local instance.
class K where
  val : Nat

set_option checkBinderAnnotations false in
@[instance_reducible]
def bogusQ [f : K → K] : Inhabited Prop := ⟨(f ⟨0⟩).val = 0⟩
opaque disguisedQ (n : Nat) : Prop := @Inhabited.default Prop (@bogusQ (fun k => k))
-- A named witness hides the same undetermined argument until eta expansion.
def copyK (k : K) : K := k
opaque disguisedNamed (n : Nat) : Prop := @Inhabited.default Prop (@bogusQ copyK)

-- Both named witnesses have the same shape as an instance saved by Lean.
-- The imported environment cannot distinguish forged from an expired local instance.
opaque afterRegisteredPred (n : Nat) : Prop := @Inhabited.default Prop later
@[instance_reducible] def forged : Inhabited Prop := ⟨False⟩
opaque afterForgedPred (n : Nat) : Prop := @Inhabited.default Prop forged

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

-- Lean leaves a proof-valued stub intact, even when the whole lambda
-- could be abstracted into an auxiliary theorem.
theorem proofType (p : Prop) (h : p) : p := h

open Lean in
run_meta do
  let type := (← getConstInfo `proofType).type
  let expected ← Meta.forallTelescope type fun xs result =>
    Elab.mkInhabitantFor m!"failed to build proof inhabitant" xs result
  let value ← Meta.abstractProof expected (cache := false)
  addDecl (.opaqueDecl { name := `fake, type, value, levelParams := [], isUnsafe := false })
  let .opaqueInfo o ← getConstInfo `fake | throwError "expected opaque fake"
  unless o.value.isConst && (← Meta.isProof o.value) do
    throwError "expected the entire proof of fake to be abstracted"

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

-- A class-valued parameter enters the local instance context for every binder kind.
partial def loop {α : Type} (i : Inhabited α) : α := loop i
partial def loopImplicit {α : Type} {i : Inhabited α} : α := loopImplicit (i := i)
partial def loopStrict {α : Type} ⦃i : Inhabited α⦄ : α := loopStrict (i := i)

-- Unifying the result needs the saved Flag, even when a downstream instance
-- with higher priority gives the opposite answer.
class Flag where
  bit : Bool

structure Box (b : Bool) where
  val : Nat

instance instFlagTrue : Flag := ⟨true⟩

partial def loopFlag (n : Nat)
    [k : ∀ [f : Flag], Inhabited (Box f.bit)] : Box true :=
  @loopFlag n k

class C (n : Nat) where
  val : Nat
  deriving Inhabited

class Poly (α : Type u) (n : Nat) where
  val : Nat
  deriving Inhabited

section
partial local instance loopC (n : Nat) : C n := loopC n
partial local instance (n : Nat) : C n := instC n
end

namespace Anonymous
partial local instance {α : Type u} (n : Nat) : Poly α n := instPoly (α := α) n
partial local instance (n : Nat) : Poly (Nat × Nat) n := Id.run do return instPolyProdNat n
partial instance (n : Nat) : C n := instC n
-- A named section keeps the namespace, so Lean disambiguates the second instance.
section Second
partial local instance (n : Nat) : C n := instC_1 n
end Second
end Anonymous

-- Unification fixes the index to n, removing the only occurrence of inst.
opaque paddedIndex (n : Nat) [k : ∀ [C n], Inhabited Prop] : Prop :=
  let inst : Inhabited Nat := @Inhabited.mk Nat n
  @Inhabited.default Prop
    (@k (Anonymous.instC (@Inhabited.default Nat inst)))

namespace Alt
scoped instance (priority := high) viaBool
    (i : Nat) [Inhabited Bool] : ProvedAt i := ⟨rfl⟩
end Alt

-- Solving k's prerequisite with p already answers the root Inhabited Prop goal.
opaque splitRoot [p : Inhabited Prop] [k : ∀ [Inhabited Prop], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k p)

-- The same saved let cannot justify two different proofs of one goal.
opaque splitProof (n : Nat)
    [p : ∀ [Inhabited Nat], ProvedAt n]
    [q : ∀ [Inhabited Nat], ProvedAt n]
    [k : ∀ [ProvedAt n] [ProvedAt n], Inhabited Prop] : Prop :=
  let inst : Inhabited Nat := ⟨n⟩
  @Inhabited.default Prop (@k (@p inst) (@q inst))

-- Inside the auxiliary proof, unification reconstructs n for both indices.
opaque splitAux (n : Nat)
    [u : ∀ (m : Nat), C m]
    [v : ∀ [C n] [C n], Nonempty Prop] : Prop :=
  @Classical.ofNonempty Prop
    (@v (u n) (u (id n)))

-- Both proofs stay inline, but replay infers Nat.zero for both arguments.
def otherZero : Nat := Nat.zero

opaque splitDirect
    [u : ∀ m : Nat, ProvedAt m]
    [k : ∀ [ProvedAt Nat.zero] [ProvedAt Nat.zero], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k (u Nat.zero) (u otherZero))

@[instance_reducible] def firstI : Inhabited Nat := ⟨0⟩
@[instance_reducible] def secondI : Inhabited Nat := firstI

class SeenI (i : Inhabited Nat) : Prop where
  ok : True

-- Unification assigns firstI to both instance arguments before replay visits them.
opaque splitAssigned
    [u : ∀ [i : Inhabited Nat], SeenI i]
    [k : ∀ [SeenI firstI] [SeenI firstI], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k (@u firstI) (@u secondI))

class Wrap (s : SeenI firstI) where
  val : Nat

-- The assigned instance is itself a proof. Keep w data-valued so the proof stays inline.
opaque splitAssignedProp
    [u : ∀ [i : Inhabited Nat], SeenI i]
    [w : ∀ [s : SeenI firstI], Wrap s]
    [k : ∀ [Wrap (@u firstI)], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k (@w (@u secondI)))

class PickB (b : outParam Bool) where
  val : Nat

class NeedB (b : Bool) where
  val : Nat

-- Local k visits both NeedB goals with fresh indices before it reaches PickB.
opaque splitReordered
    [p : NeedB true] [q : NeedB true] [r : PickB true]
    [k : ∀ {b c : Bool} [NeedB b] [NeedB c] [PickB b], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k true true p q r)

-- Registration schedules NeedB true, then PickB b, then NeedB b. Declaration
-- order would give the first goal a fresh index and hide the repeated goal.
instance (priority := low) reorderedProp {b : Bool}
    [NeedB b] [NeedB true] [PickB b] : Inhabited Prop := ⟨True⟩

opaque splitReorderedGlobal [p : NeedB true] [q : NeedB true] [r : PickB true] : Prop :=
  @Inhabited.default Prop (@reorderedProp true p q r)

-- Both PickB goals start with a fresh output and resolve to the same type.
opaque splitOutput
    [p : PickB true] [q : PickB true]
    [k : ∀ {a b : Bool} [PickB a] [PickB b], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k true true p q)

abbrev eraseU (_ : Sort u) := true

section
local instance viaLevels.{u, v}
    [PickB (eraseU (Sort u))] [PickB (eraseU (Sort v))]
    [Inhabited (Sort u)] [Inhabited (Sort v)] : Inhabited Prop := ⟨True⟩

-- The PickB goals share a table key before x and y determine the two universes.
opaque splitLevels [p : PickB true] [q : PickB true] [x : Inhabited Prop] [y : Inhabited Type] : Prop :=
  @Inhabited.default Prop (@viaLevels.{0, 1} p q x y)

-- Even with a shared PickB answer, the local x solves the root before viaLevels.
opaque sharedLevels [p : PickB true] [x : Inhabited Prop] [y : Inhabited Type] : Prop :=
  @Inhabited.default Prop (@viaLevels.{0, 1} p p x y)

-- Different prerequisites fix the two universes without solving the root.
-- Lean uses the same PickB answer for both erased indices.
local instance (priority := high + 1) viaSortedLevels.{u, v}
    [PickB (eraseU (Sort u))] [PickB (eraseU (Sort v))]
    [Nonempty (Sort u)] [Inhabited (Sort v)] : Inhabited Prop := ⟨True⟩

partial def constrainedLevels [p : PickB true] [x : Nonempty Prop] [y : Inhabited Type] : Prop :=
  @constrainedLevels p x y
end

class Stamp.{w} where
  carrier : Type w

set_option linter.checkUnivs false in
instance joint.{u, v} : Stamp.{max u v} := ⟨PUnit⟩

-- Matching the maximum leaves both universes of joint undetermined.
set_option linter.checkUnivs false in
opaque guessed.{u, v} [k : ∀ [Stamp.{max u v}], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k joint.{u, v})

abbrev chooseSort (b : Bool) : Type := if b then Prop else Nat

-- Unlike loopFlag, the conclusion is stuck on an ordinary Bool. Lean cannot
-- consume the PickB prerequisite to choose b until the conclusion matches.
opaque premature [p : PickB true]
    [k : ∀ {b : Bool} [PickB b], Inhabited (chooseSort b)] : Prop :=
  @Inhabited.default Prop (@k true p)

class FlagAt (b : Bool) where
  bit : Bool

instance flagYes : FlagAt true := ⟨true⟩

abbrev selectSort (b : Bool) : Type := Bool.rec (motive := fun _ => Type) Nat Prop b

-- The projection blocks reduction, but nested synthesis cannot assign the input b.
opaque prematureInput
    [k : ∀ {b : Bool} [f : FlagAt b], Inhabited (selectSort f.bit)] : Prop :=
  @Inhabited.default Prop (@k true flagYes)

section
def AtValue {_n : Nat} (_ : Type) := Prop

local instance pickZero : PickB true := ⟨0⟩

-- Unlike FlagAt's input, PickB's output can be inferred by nested synthesis.
partial def loopPickAt
    [k : ∀ {b : Bool} [p : PickB b], Inhabited (@AtValue p.val Nat)] : @AtValue 0 Nat :=
  @loopPickAt k

-- The explicit argument fails before Lean reaches the implicit projection.
opaque prematureImplicit
    [k : ∀ {b : Bool} [p : PickB b], Inhabited (@AtValue p.val (chooseSort b))] :
    @AtValue 0 Prop :=
  @Inhabited.default (@AtValue 0 Prop) (@k true pickZero)

-- Matching Box fixes b first. Resolving p.val must record pickZero for
-- PickB true, so the remaining prerequisite cannot use q.
opaque splitStuck [q : PickB true]
    [k : ∀ {b : Bool} [p : PickB b] [PickB true], Inhabited (@AtValue p.val (Box b))] :
    @AtValue 0 (Box true) :=
  @Inhabited.default (@AtValue 0 (Box true)) (@k true pickZero q)
end

abbrev erasePickBit (_ : Bool) := true

class FlagOut (b : outParam Bool) where
  bit : Bool

instance fromPick (b : Bool) [PickB (erasePickBit b)] : FlagOut b := ⟨b⟩

-- Nested synthesis freshens even the concrete output true. The PickB
-- prerequisite erases b, leaving the argument of fromPick undetermined.
opaque grounded [p : PickB true]
    [k : ∀ [f : FlagOut true], Inhabited (selectSort f.bit)] : Prop :=
  @Inhabited.default Prop (@k (@fromPick true p))

section
local instance flagOn : FlagOut true := ⟨true⟩
local instance flagOff : FlagOut false := ⟨false⟩

abbrev onlyTF (a b : Bool) : Type :=
  Bool.rec (motive := fun _ => Type) Nat (Bool.rec (motive := fun _ => Type) Prop Nat b) a

-- Reducing onlyTF forces two pending searches. Both outputs are still
-- unknown at lookup, so the second search must reuse the first answer.
opaque splitPending
    [k : ∀ {a b : Bool} [f : FlagOut a] [g : FlagOut b], Inhabited (onlyTF f.bit g.bit)] : Prop :=
  @Inhabited.default Prop (@k true false flagOn flagOff)

-- The generator for NeedB true drops _u, so both pending FlagOut searches
-- have the same cache key before either output is known.
set_option checkBinderAnnotations false in
opaque splitPendingQuantified
    [p : ∀ {b : Bool} [f : FlagOut b], NeedB f.bit]
    [k : ∀ [∀ _u : Unit, NeedB true] [NeedB false], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k (fun _u : Unit => @p true flagOn) (@p false flagOff))

-- Lean tries forceOn first, but its prerequisite shares the pending root.
-- The answer flagOff resolves that root before forceOn can change the output.
instance (priority := high) forceOn {b : Bool} [FlagOut b] : FlagOut true := ⟨true⟩

opaque splitPendingRoot
    [k : ∀ [f : FlagOut true], Inhabited (selectSort f.bit)] : Prop :=
  @Inhabited.default Prop (@k (@forceOn false flagOff))

-- Matching the first index of Needs fixes b before resolving f.bit.
-- Even a concrete output is freshened, so the two pending searches
-- cannot select opposite FlagOut instances.
class Needs (b bit : Bool) where
  val : Nat

opaque splitPendingDependent
    [p : ∀ {b : Bool} [f : FlagOut b], Needs b f.bit]
    [q : ∀ {b : Bool} [f : FlagOut b], NeedB f.bit]
    [k : ∀ [Needs true true] [NeedB false], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k (@p true flagOn) (@q false flagOff))
end

-- Registration schedules both NeedB goals before PickB b. The first two
-- prerequisites erase their indices, so those goals still share a table key.
section
local instance expiredOrder {b c : Bool}
    [PickB (erasePickBit b)] [PickB (erasePickBit c)]
    [NeedB b] [NeedB c] [PickB b] : Inhabited Prop := ⟨True⟩

opaque splitExpired [p : NeedB true] [q : NeedB true] [r : PickB true] : Prop :=
  @Inhabited.default Prop (@expiredOrder true true r r p q r)
end

-- Reducing the candidate conclusion erases b before matching the goal.
-- Both PickB prerequisites therefore start with a fresh output.
abbrev ErasedFlag (_ : Bool) := Flag

section
local instance viaErasedFlag {b c : Bool}
    [PickB b] [PickB c] : ErasedFlag b := ⟨true⟩

opaque splitAlias
    [p : PickB true] [q : PickB true]
    [k : ∀ [ErasedFlag true], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k (@viaErasedFlag true true p q))
end

-- Rechecking f's type fixes b to true, so both PickB goals must share an answer.
opaque splitConsumer
    [f : ErasedFlag true]
    [p : PickB true] [q : PickB true]
    [k : ∀ {b : Bool} [ErasedFlag b] [PickB b] [PickB true], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k true f p q)

abbrev ErasedPair (_ : Bool) (_ : Bool) := Flag

-- Matching Flag leaves c open. Rechecking f's assignment fixes b and c
-- before either PickB prerequisite gets its table key.
opaque splitGenerator
    [p : PickB true] [q : PickB true]
    [f : ∀ {b : Bool} [PickB b] [PickB true], ErasedPair b true]
    [k : ∀ {c : Bool} [ErasedPair true c], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k true (@f true p q))

-- Unification can erase b without assigning it until the last prerequisite.
opaque splitDelayed
    [p : PickB true] [q : PickB true]
    [k : ∀ {b : Bool} [PickB (erasePickBit b)] [PickB (erasePickBit b)]
        [PickB b], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k true p q p)

-- The first two goals share a table entry even though b and c later differ.
opaque splitDelayedTwoVars
    [p : PickB true] [q : PickB true] [r : PickB false]
    [k : ∀ {b c : Bool} [PickB (erasePickBit b)] [PickB (erasePickBit c)]
        [PickB b] [PickB c], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k true false p q p r)

-- Both outputs are unconstrained, so Lean uses r twice and never requests p.
opaque distinctOutput
    [p : PickB true] [r : PickB false]
    [k : ∀ {a b : Bool} [PickB a] [PickB b], Inhabited Prop] : Prop :=
  @Inhabited.default Prop (@k true false p r)

-- Both indices start open. The final prerequisite forces Lean to use
-- different answers to the two PickB subgoals.
partial def constrainedOutput
    [p : PickB true] [r : PickB false] [d : Needs true false]
    [k : ∀ {a b : Bool} [PickB a] [PickB b] [Needs a b], Inhabited Prop] : Prop :=
  @constrainedOutput p r d (@k)

-- Synthesis shares the answer to a data-valued goal too.
opaque splitData (n m : Nat)
    [k : ∀ [Inhabited Nat] [Inhabited Nat], Inhabited Prop] : Prop :=
  let inst : Inhabited Nat := ⟨n⟩
  let inst : Inhabited Nat := ⟨m⟩
  @Inhabited.default Prop (@k (by rename_i first; exact first) inst)

-- Removing the unused Unit binder exposes the same ProvedAt goal twice.
set_option checkBinderAnnotations false in
opaque splitQuantified (n : Nat) (b : Bool)
    [k : ∀ [∀ _u : Unit, ProvedAt n] [ProvedAt n], Inhabited Prop] : Prop :=
  let inst : Inhabited Nat := ⟨n⟩
  let inst : Inhabited Bool := ⟨b⟩
  @Inhabited.default Prop
    (@k (fun _u : Unit => @preferred n ‹Inhabited Nat›) (@Alt.viaBool n inst))

-- BoxAt and Alt can each explain one let, but this witness has only one proof.
set_option linter.unusedVariables false in
opaque paddedUnion (n : Nat) (b : Bool)
    [k : ∀ [ProvedAt (Nat.add n b.toNat)], Inhabited Prop] : Prop :=
  let inst : Inhabited Nat := ⟨n⟩
  let inst : Inhabited Bool := ⟨b⟩
  @Inhabited.default Prop
    (@k (recursiveInstance (Nat.add n b.toNat)))

-- Both prerequisites share one tabled answer, so they cannot use different lets.
set_option linter.unusedVariables false in
opaque doubleChoice (n : Nat) (b : Bool)
    [k : ∀ [ProvedAt (Nat.add n b.toNat)]
           [ProvedAt (Nat.add n b.toNat)], Inhabited Prop] : Prop :=
  let inst : Inhabited Nat := ⟨n⟩
  let inst : Inhabited Bool := ⟨b⟩
  @Inhabited.default Prop
    (@k (recursiveInstance (Nat.add n b.toNat))
        (recursiveInstance (Nat.add n b.toNat)))

-- The Good prerequisite and the second argument share a ProvedAt goal.
namespace BoxAt
scoped instance viaProof (i : Nat) [ProvedAt i] : Good i 0 := ⟨trivial⟩
end BoxAt

set_option linter.unusedVariables false in
opaque nestedChoice (n : Nat) (b : Bool)
    [k : ∀ [Good (Nat.add n b.toNat) 0]
           [ProvedAt (Nat.add n b.toNat)], Inhabited Prop] : Prop :=
  let inst : Inhabited Nat := ⟨n⟩
  let inst : Inhabited Bool := ⟨b⟩
  @Inhabited.default Prop
    (@k (@BoxAt.viaProof (Nat.add n b.toNat) (recursiveInstance (Nat.add n b.toNat)))
        (recursiveInstance (Nat.add n b.toNat)))

open Lean in
run_meta do
  for owner in [`fake, `afterPred, `afterRegisteredPred, `afterAppliedPred, `afterImplicitPred,
      `afterForgedPred, `hidden, `hiddenBinder, `hiddenGoal, `hiddenLet, `hiddenQuantified,
      `skipped, `bypass, `skippedIndex,
      `renamedLet, `proofIndex, `padded, `paddedIndex, `paddedInline, `paddedProof, `paddedProof1,
      `paddedType, `paddedUnion, `swappedProof, `reverseDomain, `doubleChoice, `nestedChoice,
      `domainDistinct, `domainLeftOnly, `domainRightOnly, `domainShared,
      `domainMergedAux, `domainMetadataOrder,
      `domainNestedDistinct, `domainNestedShared, `domainInlineRefl, `domainSplitCache,
      `splitRoot, `splitProof, `splitAux, `splitDirect, `splitAssigned, `splitAssignedProp,
      `splitLevels, `sharedLevels, `guessed,
      `premature, `prematureInput, `prematureImplicit, `splitStuck, `grounded,
      `splitPending, `splitPendingQuantified, `splitPendingRoot, `splitPendingDependent,
      `splitOutput, `splitDelayed, `splitDelayedTwoVars, `distinctOutput, `splitData, `splitQuantified,
      `splitReordered, `splitReorderedGlobal, `splitExpired, `splitAlias, `splitConsumer, `splitGenerator,
      `disguised, `disguisedQ, `disguisedNamed, `disguisedResult] do
    let name := Compiler.mkUnsafeRecName owner
    let info ← getConstInfo owner
    let fn := mkConst name (info.levelParams.map mkLevelParam)
    let value ← Meta.forallTelescope info.type fun xs _ => Meta.mkLambdaFVars xs (mkAppN fn xs)
    addDecl (.mutualDefnDecl [{
      name, type := info.type, value, levelParams := info.levelParams, safety := .partial, hints := .opaque
    }])

namespace Scoped
@[inline] protected partial scoped instance (priority := high) loopC (n : Nat) : C n := Scoped.loopC n
end Scoped

structure LocalBox (α : Type) where
  value : α

section
local instance localBox {α : Type} [Inhabited α] : Inhabited (LocalBox α) := ⟨⟨default⟩⟩
partial def loopLocal {α : Type} (i : Inhabited α) : LocalBox α := loopLocal i
end

-- Unification supplies the index of Boxed, despite its class type.
structure Boxed (i : Inhabited Nat) where
  val : Nat

section
local instance box (i : Inhabited Nat) : Inhabited (Boxed i) := ⟨⟨0⟩⟩
partial def spin (n : Nat) : Boxed ⟨n+1⟩ := spin n
end

-- The same index is fixed by the result even with an instance binder.
namespace ImplicitIndex
local instance box [i : Inhabited Nat] : Inhabited (Boxed i) := ⟨⟨0⟩⟩
partial def spin (n : Nat) : Boxed ⟨n+1⟩ := spin n
end ImplicitIndex

-- Only j occurs in the result. Unifying its type also fixes i.
namespace IndirectIndex
abbrev Index (_ : Inhabited Nat) := Inhabited Nat
local instance box [i : Inhabited Nat] (j : Index i) : Inhabited (Boxed j) := ⟨⟨0⟩⟩
partial def spin (n : Nat) (j : Index ⟨n+1⟩) : Boxed j := spin n j
end IndirectIndex

-- The result fixes k, whose type fixes j, whose type fixes i. The output x
-- belongs only to the quantified prerequisite and must not interrupt that chain.
namespace Chained
open IndirectIndex
class Mirror (x : Nat) (y : outParam Nat) where
  val : Nat
local instance mirror (x : Nat) : Mirror x x := ⟨x⟩
local instance box [i : Inhabited Nat] (j : Index i) (k : Index j)
    [∀ x : Nat, Mirror x x] : Inhabited (Boxed k) := ⟨⟨0⟩⟩
partial def spin (n : Nat) (j : Index ⟨n+1⟩) (k : Index j) : Boxed k := spin n j k
end Chained

-- Synthesizing Pick fixes both earlier binders, including the instance literal.
namespace Output
class Pick (α : outParam Type) (i : outParam (Inhabited α)) where
  val : Nat
structure B where
  val : Nat
local instance p : Pick Nat ⟨7⟩ := ⟨0⟩
section
local instance b {α : Type} [i : Inhabited α] [Pick α i] : Inhabited B := ⟨⟨0⟩⟩
partial def spin (n : Nat) : B := spin n
end

-- Lean normally rejects the unused Unit argument as a local instance input.
-- Synthesis of this prerequisite still supplies fun _ => p and fixes i to ⟨7⟩.
namespace Quantified
set_option checkBinderAnnotations false in
local instance b {α : Type} [i : Inhabited α]
    [∀ _ : Unit, Pick α i] : Inhabited B := ⟨⟨0⟩⟩
partial def spin (n : Nat) : B := spin n
end Quantified
end Output

namespace SemiOutput
class Pick (α : semiOutParam Type) (i : semiOutParam (Inhabited α)) where
  val : Nat
local instance p : Pick Nat ⟨7⟩ := ⟨0⟩
section
local instance b {α : Type} [i : Inhabited α] [Pick α i] : Inhabited Output.B := ⟨⟨0⟩⟩
partial def spin (n : Nat) : Output.B := spin n
end

-- Both outputs are outer binders even under a quantifier, with no outParam.
namespace Quantified
set_option checkBinderAnnotations false in
local instance b {α : Type} [i : Inhabited α]
    [∀ _ : Unit, Pick α i] : Inhabited Output.B := ⟨⟨0⟩⟩
partial def spin (n : Nat) : Output.B := spin n
end Quantified
end SemiOutput

-- Need (F b) can reduce to Need Nat only after Pick determines b.
section
class Pick (b : outParam Bool) where
  val : Nat
class Need (α : Type) where
  val : Nat
structure R where
  val : Nat
abbrev F (b : Bool) : Type := Bool.rec (motive := fun _ => Type) String Nat b
local instance p : Pick true := ⟨0⟩
local instance q : Need Nat := ⟨0⟩
local instance r {b : Bool} [Pick b] [Need (F b)] : Inhabited R := ⟨⟨0⟩⟩
partial def orderLoop (n : Nat) : R := orderLoop n
end

-- PickB fixes b to true before the local NeedB enabled is used.
section
structure ResultB where
  val : Nat
abbrev enabled : Bool := true
local instance pB : PickB true := ⟨0⟩
local instance rB {b : Bool} [PickB b] [NeedB b] : Inhabited ResultB := ⟨⟨0⟩⟩
partial def aliasLoop (q : NeedB enabled) : ResultB := aliasLoop q
end

-- The projection's implicit Inhabited Nat argument is fixed only by its self instance.
namespace Projected
class Supply [Inhabited Nat] extends Inhabited Output.B
local instance : Supply where default := ⟨0⟩
partial def spin (n : Nat) : Output.B := spin n
end Projected

namespace Registered
instance alt : Inhabited Nat := ⟨7⟩
opaque earlierWitness (n : Nat) : Nat := @Inhabited.default Nat alt
end Registered

-- The same kernel value with an explicit implementation route stays separate.
namespace Routed
opaque earlierWitness (n : Nat) : Nat := @Inhabited.default Nat Registered.alt
attribute [implemented_by earlierWitness._unsafe_rec] earlierWitness
end Routed
