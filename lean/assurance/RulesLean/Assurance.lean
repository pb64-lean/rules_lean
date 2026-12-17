import Lean

/-! # RulesLean.Assurance

The `run_assurance%` elaborator audits the compiled environment. Exact mode
requires an explicit partition of imported modules and bidirectional agreement
between the BUILD policy, theorem types, and trust-surface inventories. Legacy
mode is a deprecated, explicitly selected allow-list policy.
-/

namespace RulesLean.Assurance

open Lean Elab

structure Config where
  target : String := ""
  policyMode : String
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

-- String.toName returns the anonymous name on malformed input and removes
-- component quotes. Check uniqueness only after converting to Lean names.
private def parseNames (values : Array String) (field kind : String) : Except String (Array Name) := do
  let mut names := #[]
  for s in values do
    let n := s.toName
    if n.isAnonymous || n.components.any (fun c => !c.isStr || c.getString!.isEmpty) then
      throw s!"invalid {kind} '{s}' in {field}"
    if names.contains n then
      throw s!"duplicate {kind} '{s}' in {field}"
    names := names.push n
  return names

private def modulePrefixesField (j : Json) (field : String) : Except String (Array Name) := do
  parseNames (← stringsField j field) field "module prefix"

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

private def policyModeProblem? (mode : String) : Option String :=
  if mode == "exact" || mode == "legacy" then none
  else some s!"invalid policy_mode '{mode}', expected 'exact' or 'legacy'"

private def boolField (j : Json) (field : String) (dflt : Bool) : Bool :=
  (j.getObjValAs? Bool field).toOption.getD dflt

-- Json.parse overwrites repeated object keys. Walk both kinds of container
-- so we can check each decoded key before insertion, delegating all string
-- escapes, scalar values and whitespace to Lean's JSON parser.
open Std.Internal.Parsec Std.Internal.Parsec.String in
private partial def configJsonValue : Parser Json := do
  match ← peek! with
  | '{' =>
    skip; ws
    let mut obj : Std.TreeMap.Raw String Json := ∅
    while (← peek!) != '}' do
      unless obj.isEmpty do skipChar ','; ws
      skipChar '"'
      let key ← Json.Parser.str
      if obj.contains key then fail s!"duplicate JSON object key '{key}'"
      ws; skipChar ':'; ws
      obj := obj.insert key (← configJsonValue)
    skip; ws
    return .obj obj
  | '[' =>
    skip; ws
    let mut items := #[]
    while (← peek!) != ']' do
      unless items.isEmpty do skipChar ','; ws
      items := items.push (← configJsonValue)
    skip; ws
    return .arr items
  | _ => Json.Parser.anyCore

open Std.Internal.Parsec Std.Internal.Parsec.String in
def Config.parse (s : String) : Except String Config := do
  let j ← Parser.run (ws *> configJsonValue <* eof) s
  let principals ← parseNames (← stringsField j "principal_theorems") "principal_theorems" "theorem name"
  let types ← stringPairsField j "principal_theorem_types"
  let typeNames ← parseNames (types.map (·.1)) "principal_theorem_types" "theorem name"
  let audited ← modulePrefixesField j "module_prefixes"
  let unaudited ← modulePrefixesField j "unaudited_module_prefixes"
  for p in audited do
    for q in unaudited do
      if p.isPrefixOf q || q.isPrefixOf p then
        throw s!"module_prefixes and unaudited_module_prefixes overlap: {p} / {q}"
  let .ok policyMode := j.getObjValAs? String "policy_mode"
    | throw "policy_mode must be an explicit string, 'exact' or 'legacy'"
  if let some problem := policyModeProblem? policyMode then throw problem
  return {
    target := stringField j "target" ""
    policyMode
    principalTheorems := principals
    principalTheoremTypes := typeNames.zip (types.map (·.2))
    allowedAxioms := ← namesField j "allowed_axioms"
    allowedExternModules := ← modulePrefixesField j "allowed_extern_modules"
    modulePrefixes := audited
    unauditedModulePrefixes := unaudited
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
  prefixes.any fun p => !p.isAnonymous && p.isPrefixOf n

/-- Top-level module-name roots shipped inside the pinned Lean toolchain
archive.  Exact mode's environment partition accepts these implicitly: their
trust is carried by toolchain pinning, not by per-target declarations.  The
list is deliberately tight: `import Lean` (and therefore this audit framework)
transitively pulls in `Init`, `Std`, and `Lean`; `Lake` ships in the same archive
under the same trust. The other roots distributed alongside them (`Leanc`,
`LeanChecker`, `LeanIR`, `LakeMain`) are excluded driver internals. Importing
one fails the partition check. -/
private def toolchainModulePrefixes : Array Name := #[`Init, `Std, `Lean, `Lake]

/-- The audit framework itself.  Every generated audit main imports this
module, so the environment partition accepts it implicitly. -/
private def frameworkModule : Name := `RulesLean.Assurance

-- isProp, isClass? and structural recursion reset transparency internally
-- (whnfD / withReducible). Keep type inspection independent of later attributes.
-- During a .none body comparison, only reopen unfolding for type inference
-- (.default and above). isDefEq also raises transparency to .implicit for
-- implicit arguments, where unfolding the recursive implementation can loop.
private def inspectType {α : Type} (check : MetaM α) (mode : Meta.TransparencyMode := .all) : MetaM α :=
  let minMode := if mode == .none then .default else .reducible
  Meta.withTransparency mode <| Meta.withFreshCache <|
    Meta.withCanUnfoldPred (fun cfg _ => pure (!cfg.transparency.lt minMode)) check

-- mkAuxLemma can reuse another declaration's proof within this module.
private def auxProof? (env : Environment) (owner name : Name) : MetaM (Option TheoremVal) := do
  let .str _ suffix := name.eraseMacroScopes | return none
  let some indices := suffix.dropPrefix? "_proof_" | return none
  unless (indices.split '_').all (·.isNat) do return none
  if env.getModuleIdxFor? name != env.getModuleIdxFor? owner || Meta.isInstanceCore env name ||
      (← findDeclarationRangesCore? name).isSome then return none
  let some (.thmInfo thm) := env.find? name | return none
  return some thm

-- Compare closed terms, preserving Lean's proof sharing even inside auxiliary theorem types.
private partial def sameModuloAuxNames (env : Environment) (owner : Name)
    (generatedAux? : Name → Option TheoremVal) (a b : Expr) :
    StateT (Std.HashMap Name Name × NameSet) MetaM Bool := do
  let same := sameModuloAuxNames env owner generatedAux?
  match a, b with
  | .const n us, .const n' us' =>
    unless us == us' do return false
    if let some prev := (← get).1[n]? then return prev == n'
    let some gen := generatedAux? n | return n == n'
    if (← get).2.contains n' then return false
    let some saved ← auxProof? env owner n' | return false
    unless gen.levelParams == saved.levelParams do return false
    modify fun (fwd, used) => (fwd.insert n n', used.insert n')
    return (← same gen.type saved.type) && (← same gen.value saved.value)
  | .app f x, .app f' x' => return (← same f f') && (← same x x')
  | .lam n t b bi, .lam n' t' b' bi'
  | .forallE n t b bi, .forallE n' t' b' bi' =>
    return n == n' && bi == bi' && (← same t t') && (← same b b')
  | .letE n t v b nd, .letE n' t' v' b' nd' =>
    return n == n' && nd == nd' && (← same t t') && (← same v v') && (← same b b')
  | .mdata d b, .mdata d' b' => return d.entries == d'.entries && (← same b b')
  | .proj n i b, .proj n' i' b' => return n == n' && i == i' && (← same b b')
  | _, _ => return a.equal b

-- Discover candidate instances in saved proofs. Replay checks the complete proof bodies.
private partial def collectCandidates (env : Environment) (owner : Name) (e : Expr) :
    StateT (NameSet × Array Name) MetaM Unit := do
  for name in e.getUsedConstants do
    if name == owner || name == ``Inhabited.default || name == ``Classical.ofNonempty ||
        name == ``Inhabited.mk || (← get).1.contains name then continue
    if let some aux ← auxProof? env owner name then
      modify fun (seen, names) => (seen.insert name, names)
      collectCandidates env owner aux.value
    else
      modify fun (seen, names) => (seen.insert name, names.push name)

-- Preserve the order of equal-priority instances at each discrimination tree
-- leaf. The name map alone doesn't retain that order.
private def registeredCandidates (instances : Meta.Instances) (names : Array Name) :
    Array Meta.InstanceEntry :=
  let entries := names.filterMap instances.instanceNames.find?
  if entries.size ≤ 1 then entries else
    instances.discrTree.foldValues (init := #[]) fun acc entry =>
      if entries.contains entry then acc.push entry else acc

-- Restrict every synthesis step to instances evidenced by the saved stub.
private def installStubInstances (env : Environment) (owner : Name) (value : Expr) : MetaM Unit := do
  let (_, (_, names)) ← (collectCandidates env owner value).run ({}, #[])
  let instances := Meta.instanceExtension.getState env
  modifyEnv fun env => Meta.instanceExtension.modifyState env fun _ => {}
  -- Keep Lean's original keys, priority, attribute kind and synthOrder.
  for entry in registeredCandidates instances names do
    Meta.instanceExtension.add entry .local
  withOptions (Term.warn.classDefReducibility.set · false) <|
      withOptions (Meta.synthInstance.checkSynthOrder.set · true) do
    for name in names do
      if instances.instanceNames.contains name then continue
      -- An expired local instance must still pass registration at its generic type.
      try
        Meta.checkNonClassInstance (← mkConstWithLevelParams name)
        Meta.addInstance name .local 1000
      catch _ => continue
  Meta.resetSynthInstanceCache

/-- Fold a `mkInhabitantFor` stub only when base LCNF used the companion
(`safe = false`) or a noncomputable companion, type former or proof lacks LCNF.
External code and `@[implemented_by]` always prevent folding. -/
private def isPartialWrapper (env : Environment) (owner : OpaqueVal)
    (impl : DefinitionVal) : MetaM Bool := do
  if (getExternAttrData? env owner.name).isSome || (Compiler.getImplementedBy? env owner.name).isSome then
    return false
  let matched ← withoutModifyingEnv <| withoutModifyingState <|
      Meta.withLCtx {} {} <| Meta.withFreshCache <| Meta.withDefault do
    installStubInstances env owner.name owner.value
    -- addAndCompilePartial opens the original type, before addNonRec cleans up the owner's type.
    let replay := Meta.forallTelescope impl.type fun xs type =>
      Lean.Elab.mkInhabitantFor m!"failed to compile 'partial' definition `{owner.name}`" xs type
    let expected ← replay <|> do
      -- Later attributes can hide the result type or a saved parameter's type alias.
      -- Only restore instance transparency for constant aliases, never indexed functions.
      owner.value.forEach fun e => do
        let .letE `inst (.app (.const ``Inhabited _) (.const name _)) .. := e | return
        let some (.defnInfo d) := env.find? name | return
        if d.type.isSort && d.value.isConst && !(← isReducible name) then
          reducibilityExtraExt.add (name, .instanceReducible) .local
      Meta.withFreshCache <| Meta.withTransparency .all replay
    let expected ← instantiateMVars expected
    if expected.hasMVar then return false
    -- Match addNonRec's proof abstraction, sharing the cache only within this stub.
    modifyEnv fun env => Meta.auxLemmasExt.modifyState env fun _ => {}
    let abstracted ← withDeclNameForAuxNaming `_rules_lean_audit <| Meta.abstractNestedProofs expected
    let tempEnv ← getEnv
    let generatedAux? (name : Name) : Option TheoremVal := do
      guard (env.find? name).isNone
      let some (.thmInfo thm) := tempEnv.find? name | none
      return thm
    (sameModuloAuxNames env owner.name generatedAux? abstracted owner.value).run' ({}, {})
  unless matched do return false
  inspectType <| Meta.forallTelescopeReducing owner.type (whnfType := true) fun xs result => do
    if xs.isEmpty then return false
    if let some decl := Compiler.LCNF.getDeclCore? env Compiler.LCNF.baseExt owner.name then
      return !decl.safe && !(decl.value matches .extern _)
    return isNoncomputable env impl.name || result.isSort || (← Meta.whnf (← Meta.inferType result)).isProp

private def isRecCompanion (env : Environment) (owner impl : ConstantInfo) : MetaM Bool := do
  let .defnInfo d := impl | return false
  unless d.safety == .partial && d.hints == .opaque && !owner.isUnsafe && !owner.isPartial &&
      !owner.all.any (fun n => isNoncomputable env n) &&
      env.getModuleIdxFor? owner.name == env.getModuleIdxFor? impl.name &&
      owner.levelParams == impl.levelParams &&
      d.all == owner.all.map Compiler.mkUnsafeRecName &&
      d.value.getUsedConstants.any d.all.contains do return false
  -- Proof abstraction changes only the value. Both declared types start identical.
  -- addNonRecAux can turn lets into haves only on the owner's type.
  unless owner.type.equal impl.type do
    unless owner.type.equal (← inspectType (Meta.letToHave impl.type)) do return false

  if !Meta.recExt.isTagged env owner.name then
    let .opaqueInfo o := owner | return false
    return (← observing? (isPartialWrapper env o d)).getD false

  -- Replay addAndCompilePartialRec's renaming on the saved pre-definition.
  let some body := ((Structural.eqnInfoExt.find? env owner.name).map (·.value) <|>
      (WF.eqnInfoExt.find? env owner.name).map (·.value) <|>
      (PartialFixpoint.eqnInfoExt.find? env owner.name).map (·.value)) |
    -- A candidate that cannot reconstruct the proof stays in the inventory.
    return (← observing? (proofCompanion d)).getD false
  let expected := renameCalls body (owner.all.zip impl.all)
  -- The equation generator can abstract nested proofs. Permit proof
  -- irrelevance without unfolding any definitions.
  inspectType (mode := .none) (Meta.isDefEq d.value expected)
where
  renameCalls (body : Expr) (names : List (Name × Name)) : Expr :=
    body.replace fun e => do
      let .const n us := e | none
      return mkConst (← names.lookup n) us

  -- Proof-valued instances and theorems are both thmDecls. Neither has saved
  -- equation info or executable code. Compare the actual proof terms, since
  -- isDefEq would accept every proof of the same proposition.
  proofCompanion (candidate : DefinitionVal) : MetaM Bool := inspectType do
    unless (← Meta.isProp owner.type) && (← findDeclarationRangesCore? owner.name).isSome do
      return false  -- Packed helpers also have the recursion tag, but no source header.
    if owner.isTheorem && (← Meta.isClass? owner.type).isNone then return false
    let some value := owner.value? (allowOpaque := true) | return false
    withoutModifyingEnv <| withoutModifyingState do
      let fresh ← mkFreshUserName `assurance
      let names := impl.all.map fun n => (n, fresh ++ n)
      let mut group := #[]
      for (n, declName) in names do
        let d ← if n == candidate.name then pure candidate else getConstInfoDefn n
        group := group.push { (default : PreDefinition) with
          declName, kind := .theorem, levelParams := d.levelParams,
          type := d.type, value := renameCalls d.value names }
      let measures ← owner.all.toArray.mapM structuralMeasure?
      if measures.all Option.isSome then
        -- Theorem mode rebuilds the proof and its _f functional without generating code.
        (structuralRecursion ({}, #[]) group measures).run'
        let .thmInfo proof ← getConstInfo (fresh ++ impl.name) | return false
        -- Inductive predicates use generated matchers instead of an _f helper.
        -- Replay may generate a fresh matcher or reuse one from any module.
        let replayEnv ← getEnv
        let expand (e : Expr) (ns : List Name) :=
          let helpers := ns.map (· ++ `_f)
          Meta.deltaExpand e fun n => helpers.contains n || Meta.isMatcherCore replayEnv n
        return (← expand proof.value proof.all) == (← expand value owner.all)
      group.forM addAsAxiom
      let perms ← getFixedParamPerms group
      if group.size == 1 && (← matchesFixpoint value group[0]! perms.perms[0]!) then return true
      matchesWF group perms

  -- The major premise records the chosen structural argument, even when
  -- more than one argument decreases. Mutual recursion can project the result.
  structuralMeasure? (name : Name) : MetaM (Option TerminationMeasure) := do
    let some value := (env.find? name).bind (·.value? (allowOpaque := true)) | return none
    Meta.lambdaTelescope value fun xs body => Meta.letTelescope body fun _ body => do
      let app := Meta.PProdN.stripProjs body.getAppFn
      let .const n _ := app.getAppFn | return none
      -- Lean 4.35 generates a theorem for a predicate's brecOn without the
      -- auxiliary recursor tag. It has the same major premise position.
      unless isBRecOnRecursor env n do
        unless n == mkBRecOnName n.getPrefix do return none
        unless ← Meta.isInductivePredicate n.getPrefix do return none
      let some (.recInfo r) := env.find? (mkRecName n.getPrefix) | return none
      let args := app.getAppArgs ++ body.getAppArgs
      let some major := args[r.numParams + r.numMotives + r.numIndices]? | return none
      unless xs.contains major do return none
      return some { ref := .missing, structural := true, fn := ← Meta.mkLambdaFVars xs major }

  -- partial_fixpoint stores the functional as the third argument to Order.fix.
  -- Non-prefix fixed arguments cause an extra projection through owner.mutual.
  matchesFixpoint (proof : Expr) (d : PreDefinition) (perm : FixedParamPerm) : MetaM Bool := do
    let proof ← Meta.deltaExpand proof (· == owner.name ++ `mutual) (allowOpaque := true)
    Meta.lambdaTelescope d.value fun xs body => do
      let varying := perm.pickVarying xs
      let fn := proof.beta xs
      let fix := fn.getBoundedAppFn varying.size
      unless fix.isAppOfArity ``Order.fix 4 && mkAppN fix varying == fn do return false
      Meta.withLocalDeclD `f (fix.getArg! 0) fun f => do
        let expected ← Meta.transform body fun e => do
          if e.isAppOf d.declName then return .continue (mkAppN f (perm.pickVarying e.getAppArgs))
          return .continue
        return (← Meta.zetaReduce (← eraseRecAppSyntaxExpr ((fix.getArg! 2).beta (#[f] ++ varying))) (zetaDelta := false)).headBeta == (← Meta.zetaReduce expected (zetaDelta := false)).headBeta

  -- Repack the candidate just as wfRecursion does. If Lean used a separate
  -- _unary or _mutual, also check how each original calls the packed function.
  matchesWF (group : Array PreDefinition) (perms : FixedParamPerms) : MetaM Bool := do
    let varNamess ← group.mapIdxM fun i p => WF.varyingVarNames perms i p
    if varNamess.any (·.isEmpty) then return false
    let packer : Meta.ArgsPacker := { varNamess }
    let unary ← withoutModifyingEnv do
      let names := group.map (·.declName)
      let defs ← group.mapM fun p => return { p with value := ← Meta.unfoldIfArgIsAppOf names 0 p.value }
      WF.packMutual perms packer defs
    let packed := WF.mutualName perms packer #[{ group[0]! with declName := owner.all.head! }]
    let some stored := (← getConstInfo packed).value? true | return false
    if unary.declName != group[0]!.declName then
      let redirects ← WF.preDefsFromUnaryNonRec perms packer group unary
      for redirect in redirects, name in owner.all do
        let expected := renameCalls redirect.value [(unary.declName, packed)]
        if (← getConstInfo name).value? true != some expected then return false
      addAsAxiom unary
    Meta.lambdaTelescope stored fun xs fix => do
      unless xs.size == perms.numFixed &&
          (fix.isAppOfArity ``WellFounded.Nat.fix 4 || fix.isAppOfArity ``WellFounded.fix 5) do
        return false
      Meta.lambdaBoundedTelescope fix.appArg! 2 fun args body => do
        unless args.size == 2 do return false
        let call := mkAppN (mkConst unary.declName (unary.levelParams.map mkLevelParam)) xs
        let actual ← unpackWF body args[1]! call
        let params := xs.push args[0]!
        -- WF.preprocess can turn local proof lets into haves.
        if actual == unary.value.beta params then return true
        return actual == (← Meta.letToHave unary.value).beta params

  -- Invert WF.mkFix. Each recursive call F y h gained a decreasing proof h,
  -- and MatcherApp.addArg threaded F through dependent matches and casesOn.
  unpackWF (body f call : Expr) : MetaM Expr :=
    Core.transform body fun e => do
      if e.getAppFn == f && e.getAppNumArgs ≥ 2 then
        return .continue (mkAppN (mkApp call (e.getArg! 0)) (e.getAppArgs.extract 2))
      let some m ← Meta.matchMatcherApp? e (alsoCasesOn := true) | return .continue
      unless m.remaining[0]? == some f do return .continue
      let motive ← dropRecBinder f m.discrs.size m.motive
      let alts ← m.altNumParams.zipWithM (dropRecBinder f) m.alts
      return .continue { m with motive, alts, remaining := m.remaining.extract 1 }.toExpr

  dropRecBinder (f : Expr) : Nat → Expr → MetaM Expr
    | n+1, .lam x t b bi => return .lam x t (← dropRecBinder f n b) bi
    | 0, .lam _ _ b _ | 0, .forallE _ _ b _ => return b.instantiate1 f
    | _, _ => throwError "expected a recursion binder"

-- Classify each implementation once, independently of module declaration order.
private def partialDefinitions (env : Environment) (idx : ModuleIdx) : MetaM NameSet := do
  let mut partials : NameSet := {}
  for impl in env.header.moduleData[idx]!.constants do
    unless impl.isPartial do continue
    if let some owner := Compiler.isUnsafeRecName? impl.name >>= env.find? then
      if ← isRecCompanion env owner impl then
        -- For total recursion, including recursive opaques, the companion is an internal helper.
        unless Meta.recExt.isTagged env owner.name do
          partials := partials.insert owner.name
        continue
    partials := partials.insert impl.name
  return partials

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

-- Escape fields individually so an inline pattern cannot introduce another
-- entry. A literal backslash must also be distinct from every escape.
private def externField (s : String) (nameComponent := false) : String :=
  s.foldl (fun acc c => match c with
    | '\\' | ':' | '|' => (acc.push '\\').push c
    | '.' | '?' | '#' => if nameComponent then (acc.push '\\').push c else acc.push c
    | '\n' => acc ++ "\\n"
    | '\x0d' => acc ++ "\\r"
    | '\t' => acc ++ "\\t"
    | _ =>
      let n := c.toNat
      if n < 32 || (127 ≤ n && n ≤ 159) then
        (acc ++ "\\x").push (Nat.digitChar (n / 16)) |>.push (Nat.digitChar (n % 16))
      else acc.push c) ""

-- Name.toString can drop component quotes. Reserve bare dots for boundaries
-- and bare # for numeric components. Only the anonymous name has no fields.
private def externBackend (backend : Name) : String :=
  String.intercalate "." <| backend.components.map fun
    | .str _ "" => "\\e"
    | .str _ s => externField s (nameComponent := true)
    | .num _ i => s!"#{i}"
    | .anonymous => unreachable!

private def externEntryDescriptor : ExternEntry → String
  | .adhoc backend => s!"{externBackend backend}:adhoc"
  | .inline backend pattern => s!"{externBackend backend}:inline:{externField pattern}"
  | .standard backend symbol => s!"{externBackend backend}:standard:{externField symbol}"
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
    , s!"policy mode: {cfg.policyMode}{if cfg.policyMode == "legacy" then " (deprecated; exact is supported)" else ""}"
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

private def expectedTypeProblem? (ci : ConstantInfo) (text : String) : Term.TermElabM (Option String) := do
  let stx ← match Parser.runParserCategory (← getEnv) `term text with
    | .error msg => return some s!"expected type does not parse: {msg}"
    | .ok stx => pure stx
  let expected ← try
    Term.withLevelNames (← Term.getLevelNames) <| Term.withoutAutoBoundImplicit <| Term.withoutErrToSorry do
      -- The specification itself may name a type whose sort is now irreducible.
      let expected ← Meta.withTransparency .all <| Term.withSynthesize <| Term.elabType stx
      -- As in a Lean declaration, generalize universes (e.g. Type _) to
      -- rigid parameters before looking at the theorem. A monomorphic type
      -- cannot satisfy a specification quantified over all universes.
      Term.levelMVarToParam (← instantiateMVars expected)
  catch ex =>
    return some s!"expected type does not elaborate: {← ex.toMessageData.toString}"
  -- isDefEq can solve holes from the theorem itself. The specification
  -- must stand on its own before comparison.
  if expected.hasMVar then
    return some s!"expected type contains unresolved metavariables: '{text}'"
  let levels ← Meta.mkFreshLevelMVarsFor ci
  let actual := ci.type.instantiateLevelParams ci.levelParams levels
  unless ← inspectType (Meta.isDefEq actual expected) do
    return some s!"type does not definitionally equal expected '{text}'"
  return none

def runAudit (cfg : Config) : Term.TermElabM (String × Array String) := do
  if let some problem := policyModeProblem? cfg.policyMode then
    return (renderReport cfg #[] {} #[problem], #[problem])
  let env ← getEnv
  let mut violations : Array String := #[]
  let allowed := cfg.allowedAxioms.filter (· != `sorryAx)
  -- Never authorize an axiom by its display name: a private or hygienic
  -- declaration can render exactly like a trusted kernel declaration.
  let isDisallowed : Name → Bool := fun ax => !allowed.contains ax

  -- A caller can construct Config directly. Preserve every type entry even
  -- in an invalid configuration, so no earlier match can hide a later one.
  let mut checks : Array (Name × Option String) := #[]
  let mut seen : Std.HashSet Name := {}
  for theoremName in cfg.principalTheorems do
    if seen.contains theoremName then
      violations := violations.push s!"duplicate theorem name '{theoremName}' in principal_theorems"
      continue
    seen := seen.insert theoremName
    let types := cfg.principalTheoremTypes.filter (·.1 == theoremName)
    if types.isEmpty then
      checks := checks.push (theoremName, none)
    else
      if types.size > 1 then
        violations := violations.push s!"duplicate theorem name '{theoremName}' in principal_theorem_types"
      for (_, typeText) in types do
        checks := checks.push (theoremName, some typeText)
  for (key, typeText) in cfg.principalTheoremTypes do
    unless seen.contains key do
      violations := violations.push s!"unexpected theorem name '{key}' in principal_theorem_types"
      checks := checks.push (key, some typeText)

  let mut principals : Array PrincipalFinding := #[]
  for (theoremName, expectedType) in checks do
    match env.find? theoremName with
    | none =>
        principals := principals.push { name := theoremName, problems := #["not found in the environment"] }
    | some ci@(.thmInfo _) =>
        let axioms ← collectAxioms theoremName
        let bad := axioms.filter isDisallowed
        let mut problems :=
          if bad.isEmpty then #[]
          else #[s!"axiom closure exceeds the allowed set: [{fmtNames bad}]"]
        if cfg.policyMode == "exact" then
          match expectedType with
          | none => problems := problems.push "no expected theorem type configured"
          | some typeText =>
              if let some problem ← expectedTypeProblem? ci typeText then
                problems := problems.push problem
        principals := principals.push {
          name := theoremName
          expectedType := expectedType
          axioms := axioms.map (visibleName cfg env)
          problems := problems
        }
    | some ci =>
        principals := principals.push {
          name := theoremName
          expectedType := expectedType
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
    let partials ← partialDefinitions env i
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
      if partials.contains constantName then
        scan := { scan with partials := scan.partials.push shown }
      else if ci matches .opaqueInfo _ then
        unless ← inspectType (Meta.isProp ci.type) do
          scan := { scan with opaques := scan.opaques.push shown }
      if ci.isUnsafe then
        scan := { scan with unsafeConsts := scan.unsafeConsts.push shown }
      if let some externData := getExternAttrData? env constantName then
        scan := { scan with externs := scan.externs.push {
          name := shown
          module := moduleName
          descriptor := externDescriptor externData
          allowed := matchesAny cfg.allowedExternModules moduleName
        } }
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
      moduleName != frameworkModule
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
    let expected := cfg.expectedNativeTargets.qsort (· < ·)
    let actual := cfg.actualNativeTargets.qsort (· < ·)
    if expected != actual then
      violations := violations.push
        s!"native target inventory mismatch: expected [{fmtStrings expected}], got [{fmtStrings actual}]"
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
