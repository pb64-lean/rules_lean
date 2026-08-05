import Lean

/-! # RulesLean.Assurance

The `run_assurance%` elaborator audits the compiled environment.  Legacy mode
keeps the original allow-list behavior during migration.  Exact mode treats
the BUILD policy as a closed-world contract: theorem types and all trust-
surface inventories must agree in both directions.
-/

namespace RulesLean.Assurance

open Lean Elab

structure Config where
  target : String := ""
  policyMode : String := "legacy"
  principalTheorems : Array Name := #[]
  principalTheoremTypes : Array (Name × String) := #[]
  allowedAxioms : Array Name := #[]
  allowedExternModules : Array Name := #[]
  modulePrefixes : Array Name := #[]
  unauditedModulePrefixes : Array Name := #[]
  failOnUnsafe : Bool := false
  expectedUnsafeConstants : Array Name := #[]
  expectedPartialDefinitions : Array Name := #[]
  expectedOpaqueConstants : Array Name := #[]
  expectedImplementedBy : Array (Name × Name) := #[]
  expectedExternDeclarations : Array (Name × String) := #[]
  expectedNativeTargets : Array String := #[]
  actualNativeTargets : Array String := #[]
  nativeSources : Array String := #[]
  nativeLinkArtifacts : Array String := #[]
  deriving Inhabited

private def namesField (j : Json) (field : String) : Except String (Array Name) :=
  match j.getObjVal? field with
  | .error _ => .ok #[]
  | .ok v => do
      let strs : Array String ← fromJson? v
      .ok <| strs.filterMap fun s => if s.isEmpty then none else some s.toName

private def stringsField (j : Json) (field : String) : Except String (Array String) :=
  match j.getObjVal? field with
  | .error _ => .ok #[]
  | .ok v => fromJson? v

private def stringPairsField (j : Json) (field : String) : Except String (Array (String × String)) :=
  match j.getObjVal? field with
  | .error _ => .ok #[]
  | .ok v => do
      let obj ← v.getObj?
      let mut result := #[]
      for (key, value) in obj.toList do
        result := result.push (key, ← value.getStr?)
      return result

private def nameStringPairsField (j : Json) (field : String) : Except String (Array (Name × String)) := do
  return (← stringPairsField j field).map fun (key, value) => (key.toName, value)

private def namePairsField (j : Json) (field : String) : Except String (Array (Name × Name)) := do
  return (← stringPairsField j field).map fun (key, value) => (key.toName, value.toName)

private def stringField (j : Json) (field dflt : String) : String :=
  (j.getObjValAs? String field).toOption.getD dflt

private def boolField (j : Json) (field : String) (dflt : Bool) : Bool :=
  (j.getObjValAs? Bool field).toOption.getD dflt

def Config.parse (s : String) : Except String Config := do
  let j ← Json.parse s
  return {
    target := stringField j "target" ""
    policyMode := stringField j "policy_mode" "legacy"
    principalTheorems := ← namesField j "principal_theorems"
    principalTheoremTypes := ← nameStringPairsField j "principal_theorem_types"
    allowedAxioms := ← namesField j "allowed_axioms"
    allowedExternModules := ← namesField j "allowed_extern_modules"
    modulePrefixes := ← namesField j "module_prefixes"
    unauditedModulePrefixes := ← namesField j "unaudited_module_prefixes"
    failOnUnsafe := boolField j "fail_on_unsafe" false
    expectedUnsafeConstants := ← namesField j "expected_unsafe_constants"
    expectedPartialDefinitions := ← namesField j "expected_partial_definitions"
    expectedOpaqueConstants := ← namesField j "expected_opaque_constants"
    expectedImplementedBy := ← namePairsField j "expected_implemented_by"
    expectedExternDeclarations := ← nameStringPairsField j "expected_extern_declarations"
    expectedNativeTargets := ← stringsField j "expected_native_targets"
    actualNativeTargets := ← stringsField j "actual_native_targets"
    nativeSources := ← stringsField j "native_sources"
    nativeLinkArtifacts := ← stringsField j "native_link_artifacts"
  }

structure PrincipalFinding where
  name : Name
  expectedType : Option String := none
  axioms : Array Name := #[]
  problems : Array String := #[]

structure ExternFinding where
  name : Name
  module : Name
  descriptor : String
  allowed : Bool

structure ScanFindings where
  modules : Array Name := #[]
  constCount : Nat := 0
  declaredAxioms : Array (Name × Bool) := #[]
  sorried : Array Name := #[]
  axiomUses : Array (Name × Array Name) := #[]
  unsafeConsts : Array Name := #[]
  externs : Array ExternFinding := #[]
  opaques : Array Name := #[]
  partials : Array Name := #[]
  implementedBy : Array (Name × Name) := #[]

private def kindName : ConstantInfo → String
  | .axiomInfo _ => "axiom"
  | .defnInfo _ => "definition"
  | .thmInfo _ => "theorem"
  | .opaqueInfo _ => "opaque"
  | .quotInfo _ => "quotient primitive"
  | .inductInfo _ => "inductive type"
  | .ctorInfo _ => "constructor"
  | .recInfo _ => "recursor"

private def matchesAny (prefixes : Array Name) (n : Name) : Bool :=
  prefixes.any fun p => p.isPrefixOf n

/-- Top-level module-name roots shipped inside the pinned Lean toolchain
archive.  Exact mode's environment partition accepts these implicitly: their
trust is carried by toolchain pinning, not by per-target declarations.  The
list is kept deliberately tight: `Init`, `Std`, and `Lean` are what `import
Lean` (and therefore this audit framework) transitively pulls in today, and
`Lake` ships in the same archive under the same trust.  The remaining roots
distributed alongside them (`Leanc`, `LeanChecker`, `LeanIR`, `LakeMain`) are
driver internals never imported by library code, so they stay outside the
allowlist and would fail the partition check if they ever appeared. -/
private def toolchainModulePrefixes : Array Name := #[`Init, `Std, `Lean, `Lake]

/-- The audit framework itself.  Every generated audit main imports this
module, so the environment partition accepts it implicitly. -/
private def frameworkModulePrefix : Name := `RulesLean.Assurance

private def isUnsafeRecCompanion : Name → Bool
  | .str _ "_unsafe_rec" => true
  | _ => false

private def isPartialDef (env : Environment) (n : Name) (ci : ConstantInfo) : Bool :=
  (ci matches .opaqueInfo _) && (env.find? (.str n "_unsafe_rec")).isSome

private def visibleName (cfg : Config) (env : Environment) (n : Name) : Name :=
  if cfg.policyMode != "exact" then
    n
  else
    let clean := n.eraseMacroScopes
    let user := privateToUserName clean
    if !isPrivateName clean then
      user
    else
      -- Compiler-generated private helpers often have generic user names such
      -- as `Except.map.match_1`.  Prefix those with their declaring module so
      -- exact inventories remain stable without conflating helpers from every
      -- imported file.  Ordinary private declarations already carry their
      -- namespace and are left unchanged.
      match env.getModuleIdxFor? clean with
      | none => user
      | some idx =>
          let moduleName := env.header.moduleNames[idx.toNat]!
          if moduleName.isPrefixOf user then user else moduleName ++ user

private partial def taintOf (env : Environment) (isDisallowed : Name → Bool)
    (n : Name) : StateM (Std.HashMap Name (Array Name)) (Array Name) := do
  if let some result := (← get).get? n then
    return result
  modify (·.insert n #[])
  let mut result : Array Name := #[]
  if let some ci := env.find? n then
    if (ci matches .axiomInfo _) && isDisallowed n then
      result := result.push n
    for used in ci.getUsedConstantsAsSet do
      for ax in (← taintOf env isDisallowed used) do
        unless result.contains ax do
          result := result.push ax
  modify (·.insert n result)
  return result

private def lookupNameString (entries : Array (Name × String)) (key : Name) : Option String :=
  (entries.find? fun entry => entry.1 == key).map (·.2)

private def lookupNameName (entries : Array (Name × Name)) (key : Name) : Option Name :=
  (entries.find? fun entry => entry.1 == key).map (·.2)

private def externEntryDescriptor : ExternEntry → String
  | .adhoc backend => s!"{backend}:adhoc"
  | .inline backend pattern => s!"{backend}:inline:{pattern}"
  | .standard backend symbol => s!"{backend}:standard:{symbol}"
  | .opaque => "all:opaque"

private def externDescriptor (data : ExternAttrData) : String :=
  String.intercalate "|" (data.entries.map externEntryDescriptor)

private def fmtNames (names : Array Name) : String :=
  if names.isEmpty then "none" else String.intercalate ", " (names.toList.map toString)

private def fmtNamesCapped (names : Array Name) (cap : Nat := 20) : String :=
  if names.size ≤ cap then fmtNames names
  else s!"{fmtNames (names.extract 0 cap)}, … and {names.size - cap} more"

private def fmtStrings (values : Array String) : String :=
  if values.isEmpty then "none" else String.intercalate ", " values.toList

private def jsonNames (names : Array Name) : Json :=
  Json.arr (names.map fun n => Json.str (toString n))

private def jsonStrings (values : Array String) : Json :=
  Json.arr (values.map Json.str)

private def nameInventoryViolations (kind : String) (expected actual : Array Name) : Array String :=
  let missing := expected.filter fun n => !actual.contains n
  let unexpected := actual.filter fun n => !expected.contains n
  (if missing.isEmpty then #[] else #[s!"{kind}: missing expected [{fmtNames missing}]"]) ++
    (if unexpected.isEmpty then #[] else #[s!"{kind}: unexpected [{fmtNames unexpected}]"])

private def nameMapViolations (kind : String) (expected actual : Array (Name × Name)) : Array String := Id.run do
  let mut problems := #[]
  for (key, value) in expected do
    match lookupNameName actual key with
    | none => problems := problems.push s!"{kind}: missing expected {key} -> {value}"
    | some actualValue =>
        if actualValue != value then
          problems := problems.push s!"{kind}: {key} expected {value}, got {actualValue}"
  for (key, value) in actual do
    if (lookupNameName expected key).isNone then
      problems := problems.push s!"{kind}: unexpected {key} -> {value}"
  return problems

private def stringMapViolations (kind : String) (expected actual : Array (Name × String)) : Array String := Id.run do
  let mut problems := #[]
  for (key, value) in expected do
    match lookupNameString actual key with
    | none => problems := problems.push s!"{kind}: missing expected {key} -> {value}"
    | some actualValue =>
        if actualValue != value then
          problems := problems.push s!"{kind}: {key} expected '{value}', got '{actualValue}'"
  for (key, value) in actual do
    if (lookupNameString expected key).isNone then
      problems := problems.push s!"{kind}: unexpected {key} -> {value}"
  return problems

def renderReport (cfg : Config) (principals : Array PrincipalFinding)
    (scan : ScanFindings) (violations : Array String) : String :=
  let status := if violations.isEmpty then "PASS" else "FAIL"
  let principalLines :=
    if principals.isEmpty then ["principal theorems: none configured"]
    else
      s!"principal theorems ({principals.size}):" :: principals.toList.map fun p =>
        if p.problems.isEmpty then
          s!"  PASS {p.name}  axioms: [{fmtNames p.axioms}]"
        else
          s!"  FAIL {p.name}  {String.intercalate "; " p.problems.toList}"
  let externLine :=
    if scan.externs.isEmpty then "@[extern] declarations: none"
    else "@[extern] declarations: " ++ String.intercalate ", "
      (scan.externs.toList.map fun e => s!"{e.name}={e.descriptor}")
  let implementedLine :=
    if scan.implementedBy.isEmpty then "@[implemented_by] declarations: none"
    else "@[implemented_by] declarations: " ++ String.intercalate ", "
      (scan.implementedBy.toList.map fun (source, impl) => s!"{source}->{impl}")
  let summary := String.intercalate "\n" <|
    [ s!"lean_assurance_test report for {cfg.target}"
    , s!"status: {status}"
    , s!"policy mode: {cfg.policyMode}{if cfg.policyMode == "legacy" then " (deprecated; migrate to exact)" else ""}"
    ] ++ principalLines ++
    [ s!"scope: {scan.modules.size} module(s), {scan.constCount} constant(s) scanned (prefixes: {fmtNames cfg.modulePrefixes}; unaudited prefixes: {fmtNames cfg.unauditedModulePrefixes})"
    , s!"sorry-dependent constants: {fmtNames scan.sorried}"
    , s!"unsafe constants: {fmtNames scan.unsafeConsts}"
    , externLine
    , implementedLine
    , s!"opaque constants: {fmtNames scan.opaques}"
    , s!"partial definitions: {fmtNames scan.partials}"
    , s!"native targets: {fmtStrings cfg.actualNativeTargets}"
    , s!"allowed axioms: {fmtNames cfg.allowedAxioms}"
    ] ++ (if violations.isEmpty then [] else "violations:" :: violations.toList.map ("  - " ++ ·))
  let json := Json.mkObj
    [ ("target", Json.str cfg.target)
    , ("status", Json.str (if violations.isEmpty then "pass" else "fail"))
    , ("policy_mode", Json.str cfg.policyMode)
    , ("principal_theorems", Json.arr <| principals.map fun p => Json.mkObj
        [ ("name", Json.str (toString p.name))
        , ("expected_type", p.expectedType.map Json.str |>.getD Json.null)
        , ("axioms", jsonNames p.axioms)
        , ("problems", Json.arr (p.problems.map Json.str))
        ])
    , ("scope", Json.mkObj
        [ ("modules", jsonNames scan.modules)
        , ("constants_scanned", Json.num scan.constCount)
        , ("module_prefixes", jsonNames cfg.modulePrefixes)
        , ("unaudited_module_prefixes", jsonNames cfg.unauditedModulePrefixes)
        ])
    , ("declared_axioms", Json.arr <| scan.declaredAxioms.map fun (ax, allowed) =>
        Json.mkObj [("name", Json.str (toString ax)), ("allowed", Json.bool allowed)])
    , ("sorry", jsonNames scan.sorried)
    , ("disallowed_axiom_uses", Json.arr <| scan.axiomUses.map fun (constant, axioms) =>
        Json.mkObj [("name", Json.str (toString constant)), ("axioms", jsonNames axioms)])
    , ("unsafe", jsonNames scan.unsafeConsts)
    , ("extern", Json.arr <| scan.externs.map fun e => Json.mkObj
        [ ("name", Json.str (toString e.name))
        , ("module", Json.str (toString e.module))
        , ("descriptor", Json.str e.descriptor)
        ])
    , ("implemented_by", Json.arr <| scan.implementedBy.map fun (source, impl) =>
        Json.mkObj [("source", Json.str (toString source)), ("implementation", Json.str (toString impl))])
    , ("opaque", jsonNames scan.opaques)
    , ("partial", jsonNames scan.partials)
    , ("native", Json.mkObj
        [ ("targets", jsonStrings cfg.actualNativeTargets)
        , ("sources", jsonStrings cfg.nativeSources)
        , ("link_artifacts", jsonStrings cfg.nativeLinkArtifacts)
        ])
    , ("violations", Json.arr (violations.map Json.str))
    ]
  summary ++ "\n--- JSON ---\n" ++ json.pretty

def runAudit (cfg : Config) : Term.TermElabM (String × Array String) := do
  let env ← getEnv
  let mut violations : Array String := #[]
  let allowed := cfg.allowedAxioms.filter (· != `sorryAx)
  let isDisallowed : Name → Bool := fun ax =>
    !allowed.contains ax && !allowed.contains (visibleName cfg env ax)

  let mut principals : Array PrincipalFinding := #[]
  for theoremName in cfg.principalTheorems do
    match env.find? theoremName with
    | none =>
        principals := principals.push { name := theoremName, problems := #["not found in the environment"] }
    | some ci@(.thmInfo _) =>
        let axioms ← collectAxioms theoremName
        let bad := axioms.filter isDisallowed
        let mut problems :=
          if bad.isEmpty then #[]
          else #[s!"axiom closure exceeds the allowed set: [{fmtNames bad}]"]
        let expectedType := lookupNameString cfg.principalTheoremTypes theoremName
        if cfg.policyMode == "exact" then
          match expectedType with
          | none => problems := problems.push "no expected theorem type configured"
          | some typeText =>
              match Parser.runParserCategory env `term typeText with
              | .error error => problems := problems.push s!"expected type does not parse: {error}"
              | .ok typeSyntax =>
                  let elaborated ← Term.withoutAutoBoundImplicit <| Term.elabType typeSyntax
                  let levels ← Meta.mkFreshLevelMVarsFor ci
                  let actual := ci.type.instantiateLevelParams ci.levelParams levels
                  unless ← Meta.isDefEq actual elaborated do
                    problems := problems.push s!"type does not definitionally equal expected '{typeText}'"
        principals := principals.push {
          name := theoremName
          expectedType := expectedType
          axioms := axioms.map (visibleName cfg env)
          problems := problems
        }
    | some ci =>
        principals := principals.push {
          name := theoremName
          expectedType := lookupNameString cfg.principalTheoremTypes theoremName
          problems := #[s!"is a {kindName ci}, not a theorem"]
        }
  for principal in principals do
    for problem in principal.problems do
      violations := violations.push s!"principal theorem {principal.name}: {problem}"

  let moduleNames := env.header.moduleNames
  let moduleData := env.header.moduleData
  let mut scan : ScanFindings := {}
  let mut cache : Std.HashMap Name (Array Name) := {}
  let mut normalized : Std.HashMap Name (Array Name) := {}
  for i in [0:moduleNames.size] do
    let moduleName := moduleNames[i]!
    unless matchesAny cfg.modulePrefixes moduleName do
      continue
    scan := { scan with modules := scan.modules.push moduleName }
    for constantName in moduleData[i]!.constNames do
      let some ci := env.find? constantName | continue
      let shown := visibleName cfg env constantName
      if cfg.policyMode == "exact" then
        let originals := normalized.getD shown #[]
        unless originals.contains constantName do
          normalized := normalized.insert shown (originals.push constantName)
      scan := { scan with constCount := scan.constCount + 1 }

      let (taint, nextCache) := (taintOf env isDisallowed constantName).run cache
      cache := nextCache
      let taint := if ci matches .axiomInfo _ then taint.filter (· != constantName) else taint
      if taint.contains `sorryAx then
        scan := { scan with sorried := scan.sorried.push shown }
      let otherBad := taint.filter (· != `sorryAx)
      unless otherBad.isEmpty do
        scan := { scan with axiomUses := scan.axiomUses.push (shown, otherBad.map (visibleName cfg env)) }

      if ci matches .axiomInfo _ then
        scan := { scan with declaredAxioms := scan.declaredAxioms.push (shown, !isDisallowed constantName) }
      let partialDef := isPartialDef env constantName ci
      if partialDef then
        scan := { scan with partials := scan.partials.push shown }
      else if ci matches .opaqueInfo _ then
        unless ← Meta.isProp ci.type do
          scan := { scan with opaques := scan.opaques.push shown }
      if ci.isUnsafe && !isUnsafeRecCompanion constantName then
        scan := { scan with unsafeConsts := scan.unsafeConsts.push shown }
      if let some externData := getExternAttrData? env constantName then
        scan := { scan with externs := scan.externs.push {
          name := shown
          module := moduleName
          descriptor := externDescriptor externData
          allowed := matchesAny cfg.allowedExternModules moduleName
        } }
      if !partialDef && !isUnsafeRecCompanion constantName then
        if let some impl := Compiler.getImplementedBy? env constantName then
          scan := { scan with implementedBy := scan.implementedBy.push (shown, visibleName cfg env impl) }

  if scan.modules.isEmpty then
    violations := violations.push s!"no imported module matches module_prefixes [{fmtNames cfg.modulePrefixes}]"
  for constant in scan.sorried do
    violations := violations.push s!"{constant}: dependency closure contains sorryAx (proof hole)"
  for (ax, ok) in scan.declaredAxioms do
    unless ok do
      violations := violations.push s!"{ax}: axiom declared outside the allowed set"
  for (constant, axioms) in scan.axiomUses do
    violations := violations.push s!"{constant}: depends on disallowed axiom(s) [{fmtNames axioms}]"

  if cfg.policyMode == "exact" then
    -- Environment partition: every module in the transitive import closure
    -- must be audited here (module_prefixes), declared as audited elsewhere
    -- (unaudited_module_prefixes), or part of the pinned toolchain / the
    -- audit framework itself.  Anything else escapes every inventory above,
    -- so it is a policy violation.
    let uncovered := moduleNames.filter fun moduleName =>
      !matchesAny cfg.modulePrefixes moduleName &&
      !matchesAny cfg.unauditedModulePrefixes moduleName &&
      !matchesAny toolchainModulePrefixes moduleName &&
      !frameworkModulePrefix.isPrefixOf moduleName
    unless uncovered.isEmpty do
      violations := violations.push <|
        s!"environment coverage: {uncovered.size} imported module(s) match neither " ++
        s!"module_prefixes nor unaudited_module_prefixes nor the toolchain allowlist: " ++
        s!"[{fmtNamesCapped uncovered}]; extend module_prefixes to audit them here, or " ++
        s!"declare them in unaudited_module_prefixes if they are audited elsewhere"
    -- Name normalization must be unambiguous wherever the policy speaks: if
    -- two scanned constants render to the same user-facing name, the exact
    -- contract could no longer say which constant an inventory entry refers
    -- to.  Compiler-generated hygienic helpers also erase to one rendering
    -- (`deriving BEq, DecidableEq` each emit a `match_on_same_ctor` helper),
    -- but nothing in the report ever states anything about them, so a
    -- collision is a violation only when the collided rendering actually
    -- appears in an inventory or violation above.
    let mut reported : Std.HashSet Name := {}
    for constant in scan.sorried do reported := reported.insert constant
    for (constant, _) in scan.axiomUses do reported := reported.insert constant
    for (ax, _) in scan.declaredAxioms do reported := reported.insert ax
    for constant in scan.unsafeConsts do reported := reported.insert constant
    for constant in scan.opaques do reported := reported.insert constant
    for constant in scan.partials do reported := reported.insert constant
    for finding in scan.externs do reported := reported.insert finding.name
    for (source, impl) in scan.implementedBy do
      reported := (reported.insert source).insert impl
    let collided := normalized.toArray.filter fun (shown, originals) =>
      originals.size > 1 && reported.contains shown
    for (shown, originals) in collided.qsort (fun a b => a.1.toString < b.1.toString) do
      violations := violations.push
        s!"name normalization collision: [{fmtNames originals}] all render as {shown}"
    violations := violations ++ nameInventoryViolations "unsafe constants" cfg.expectedUnsafeConstants scan.unsafeConsts
    violations := violations ++ nameInventoryViolations "partial definitions" cfg.expectedPartialDefinitions scan.partials
    violations := violations ++ nameInventoryViolations "opaque constants" cfg.expectedOpaqueConstants scan.opaques
    violations := violations ++ nameMapViolations "implemented_by declarations" cfg.expectedImplementedBy scan.implementedBy
    let actualExterns := scan.externs.map fun finding => (finding.name, finding.descriptor)
    violations := violations ++ stringMapViolations "extern declarations" cfg.expectedExternDeclarations actualExterns
  else
    if cfg.failOnUnsafe then
      for constant in scan.unsafeConsts do
        violations := violations.push s!"{constant}: unsafe constant (fail_on_unsafe policy)"
    for finding in scan.externs do
      unless finding.allowed do
        violations := violations.push
          s!"{finding.name}: @[extern] in module {finding.module}, which is not covered by allowed_extern_modules"

  return (renderReport { cfg with allowedAxioms := allowed } principals scan violations, violations)

syntax (name := runAssurance) "run_assurance%" str : term
syntax (name := runAssuranceFailure) "run_assurance_failure%" str str : term

private def parseAuditConfig (stx : Syntax) : Term.TermElabM Config := do
  let some cfgStr := stx.isStrLit?
    | throwErrorAt stx "expected a string literal assurance configuration"
  match Config.parse cfgStr with
  | .error error => throwErrorAt stx "invalid JSON assurance configuration: {error}"
  | .ok cfg => pure cfg

@[term_elab runAssurance] def elabRunAssurance : Term.TermElab := fun stx _ => do
  let cfg ← parseAuditConfig stx[1]
  let (report, violations) ← runAudit cfg
  if violations.isEmpty then
    return mkStrLit report
  else
    let bullets := String.intercalate "\n" (violations.toList.map ("  - " ++ ·))
    throwErrorAt stx "lean_assurance_test policy violations:\n{bullets}\n\n{report}"

/-- Test-fixture elaborator: succeeds only when the audit fails and at least
one violation contains the required substring.  This keeps negative assurance
cases in ordinary `bazel test //...` without providing a production waiver:
the Starlark macro accepts it only on explicitly tagged exact-policy fixtures. -/
@[term_elab runAssuranceFailure] def elabRunAssuranceFailure : Term.TermElab := fun stx _ => do
  let cfg ← parseAuditConfig stx[1]
  let some expected := stx[2].isStrLit?
    | throwErrorAt stx[2] "expected a string literal violation substring"
  let (report, violations) ← runAudit cfg
  if violations.isEmpty then
    throwErrorAt stx "negative assurance fixture unexpectedly passed"
  unless violations.any (·.contains expected) do
    let bullets := String.intercalate "\n" (violations.toList.map ("  - " ++ ·))
    throwErrorAt stx
      "negative assurance fixture did not contain expected violation '{expected}':\n{bullets}"
  return mkStrLit report

end RulesLean.Assurance
