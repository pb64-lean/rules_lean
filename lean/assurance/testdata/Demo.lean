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
