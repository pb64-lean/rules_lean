/-! Clean demo library for the lean_assurance_test example: a definition,
a proved theorem (the principal theorem), and a partial definition that
exercises the report's trust-surface inventory. -/

/-- Doubles a natural number. -/
def double (n : Nat) : Nat := n + n

/-- Doubling distributes over addition. -/
theorem double_add (m n : Nat) : double (m + n) = double m + double n := by
  simp [double, Nat.add_assoc, Nat.add_left_comm]

/-- Repeated halving; exercises partial-definition reporting. -/
partial def churn (n : Nat) : Nat :=
  if n < 2 then n else churn (n / 2)

-- A genuine total recursive implementation, including an abstracted proof.
def elemAt : (xs : List Nat) → Fin xs.length → Nat
  | x :: _, ⟨0, _⟩ => x
  | _ :: xs, ⟨n + 1, h⟩ => elemAt xs ⟨n, Nat.le_of_succ_le_succ h⟩

/-- Exercises exact-mode name normalization on compiler-generated helpers:
on an inductive this large, `deriving BEq, DecidableEq` each generate their
own hygienic `Outcome.match_on_same_ctor` helper, and the two hygienic names
erase to the same user-facing rendering. The collision is harmless — no
inventory or violation ever states anything about that rendering — so the
audit must stay green. -/
inductive Outcome where
  | c1 (value : Nat)
  | c2 (value : Nat)
  | c3 (value : Nat)
  | c4 (value : Nat)
  | c5 (value : Nat)
  | c6 (value : Nat)
  | c7 (value : Nat)
  | c8 (value : Nat)
  | c9 (value : Nat)
  | c10 (value : Nat)
  deriving BEq, DecidableEq

theorem polyRefl (T : Type u) : T = T := rfl
theorem monoRefl (T : Type) : T = T := rfl
