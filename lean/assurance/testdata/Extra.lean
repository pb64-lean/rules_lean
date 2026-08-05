/-! Clean helper module that the environment-partition testdata deliberately
leaves outside `module_prefixes`: undeclared, it must fail exact mode's
coverage check; declared in `unaudited_module_prefixes`, it must pass. -/

/-- A trivially provable definition; the content is irrelevant to the check. -/
def extraValue : Nat := 41

/-- Proved so the module itself carries no violations of its own. -/
theorem extraValue_eq : extraValue = 41 := rfl
