/-! Library with deliberate trust holes: used by the manual, expected-to-fail
assurance target to demonstrate policy-driven build failure. -/

/-- A deliberately unproved statement: `sorryAx` must always fail the audit. -/
theorem oneEqTwo : 1 = 2 := sorry

/-- An axiom outside the default allowed set. -/
axiom mysteryAxiom : True

/-- Depends on a disallowed axiom declared above. -/
theorem viaAxiom : True := mysteryAxiom
