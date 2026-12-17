import RulesLean.Assurance
import RulesLean.Assurance.Extra
import Demo
import Holey

open Lean Elab RulesLean.Assurance

-- When replaying leRec, Lean can reuse the importing module's other.match_2.
set_option linter.defProp false in
def other : ∀ m : Nat, 0 ≤ m → True
  | _, .refl => trivial
  | _, .step h => other _ h
termination_by structural _ h => h

example : String := run_assurance% r#"{
  "policy_mode":"exact", "module_prefixes":["RulesLean.Assurance.Extra"],
  "unaudited_module_prefixes":["Demo","Holey"],
  "expected_opaque_constants":["inlineOnly","separateC","controls","simpleSymbol",
    "oneComponent","twoComponents"],
  "expected_extern_declarations":{
    "inlineOnly":"llvm:inline:x\\|c\\:standard\\:lean_uint64_sub|all:standard:lean_uint64_add",
    "separateC":"llvm:inline:x|c:standard:lean_uint64_sub|all:standard:lean_uint64_add",
    "controls":"llvm:inline:x\\\\n\\n\\r\\t|all:standard:lean_uint64_add",
    "simpleSymbol":"all:standard:lean_uint64_add",
    "oneComponent":"\\?x\\.y:inline:x|all:standard:lean_uint64_add",
    "twoComponents":"\\?x.y:inline:x|all:standard:lean_uint64_add"
  },
  "allowed_axioms":["propext","Classical.choice","Quot.sound"]
}"#

-- The policy for separateC must not authorize the single inline pattern.
example : String := run_assurance_failure% r#"{
  "policy_mode":"exact", "module_prefixes":["RulesLean.Assurance.Extra"],
  "expected_extern_declarations":{
    "inlineOnly":"llvm:inline:x|c:standard:lean_uint64_sub|all:standard:lean_uint64_add"
  }
}"# "extern declarations: inlineOnly expected"

-- Check the Lean parser independently of the Bazel policy validator.
run_meta do
  for json in ["{}", r#"{"policy_mode":false}"#, r#"{"policy_mode":"excat"}"#] do
    let .error msg := Config.parse json | throwError "accepted invalid policy_mode in {json}"
    unless msg.contains "policy_mode" do throwError msg
  for value in ["", "Vendor.*", "Vendor.", ".Vendor", "Vendor..Lib", "«»", "Vendor.3"] do
    let json := Json.mkObj [("unaudited_module_prefixes", toJson #[value])]
    let .error msg := Config.parse json.compress | throwError "accepted prefix '{value}'"
    unless msg.contains "invalid module prefix" do throwError msg
  let .error msg := Config.parse
      r#"{"module_prefixes":["«Vendor».Lib"],"unaudited_module_prefixes":["Vendor"]}"#
    | throwError "accepted overlapping prefixes"
  unless msg.contains "module_prefixes and unaudited_module_prefixes overlap" do throwError msg
  for (field, value) in [
      ("principal_theorems", toJson #["double_add", "«double_add»"]),
      ("principal_theorem_types", Json.mkObj [
        ("double_add", .str "∀ (m n : Nat), double (m+n) = double m + double n"),
        ("«double_add»", .str "_")])] do
    let .error msg := Config.parse (Json.mkObj [(field, value)]).compress
      | throwError "accepted duplicate theorem in {field}"
    unless msg.contains "duplicate theorem name" && msg.contains field do throwError msg

-- Supply raw text: constructing Json objects would already erase duplicates.
run_cmd Command.liftTermElabM do
  let policy := r#"{
    "policy_mode":"exact", "module_prefixes":["Demo"],
    "unaudited_module_prefixes":["Holey","RulesLean.Assurance.Extra"],
    "allowed_axioms":["propext","Classical.choice","Quot.sound"],
    "expected_partial_definitions":["churn"], "principal_theorems":["double_add"],
    "principal_theorem_types":{"#
  let valid := r#""double_add":"∀ (m n : Nat), double (m+n) = double m + double n"}}"#
  let elabAudit := fun (json : String) => do
    let stx ← `(run_assurance% $(quote json))
    discard <| Term.withoutErrToSorry <| Term.elabTerm stx none
  elabAudit (policy ++ valid)
  for (key, json) in [
      ("double_add", policy ++ r#""double_add":"InvalidType","# ++ valid),
      ("double_add", policy ++ r#""double\u005fadd":"InvalidType","# ++ valid),
      ("target", r#"{"target":0, "target":1}"#),
      ("foo", r#"{"expected_implemented_by":{"foo":"x","foo":"y"}}"#),
      ("foo", r#"{"expected_extern_declarations":{"foo":"x","foo":"y"}}"#),
      ("a\"\\", r#"{"nested":[{"a\"\\":null,"a\u0022\u005c":false}]}"#)] do
    let .error msg := Config.parse json | throwError "accepted duplicate key '{key}'"
    unless msg.contains s!"duplicate JSON object key '{key}'" do throwError msg
    try
      elabAudit json
      throwError "run_assurance% accepted duplicate key '{key}'"
    catch ex =>
      unless (← ex.toMessageData.toString).contains s!"invalid JSON assurance configuration: {msg}" do
        throw ex
  -- Identical keys in separate objects and punctuation in strings are legal.
  let .ok _ := Config.parse r#"{"policy_mode":"exact","other":[{"a":"\":{}"},{"a":1.5e2}]}"#
    | throwError "rejected valid JSON"
  for (json, expected) in [
      (r#"{"policy_mode":"exact","bad":0,}"#, "offset 31: expected: '\"'"),
      (r#"{"policy_mode":"exact","bad":[1,]}"#, "offset 32: unexpected input"),
      (r#"{"policy_mode":"exact"}{}"#, "offset 23: expected end of input")] do
    let .error msg := Config.parse json | throwError "accepted malformed JSON '{json}'"
    unless msg == expected do throwError "expected '{expected}' for {json}, got '{msg}'"

-- Audit the actual List.mapMonoM and a sample of recursive Init/Std code.
-- The explicit implementation remains visible, with no partial definitions.
run_cmd Command.liftTermElabM do
  let impl := `Init.Data.List.BasicAux.List.mapMonoMImp
  let (_, errors) ← runAudit {
    policyMode := "exact"
    modulePrefixes := #[`Init.Data.List.Basic, `Init.Data.List.BasicAux,
      `Std.Data.DTreeMap.Internal.Queries, `Std.Data.DTreeMap.Internal.Operations]
    unauditedModulePrefixes := #[`Demo, `Holey, `RulesLean.Assurance.Extra]
    allowedAxioms := #[`propext, `Classical.choice, `Quot.sound]
    expectedUnsafeConstants := #[impl]
    expectedImplementedBy := #[(`List.mapMonoM, impl)]
  }
  unless errors.isEmpty do throwError "unexpected Init/Std inventory: {errors}"

def SpecSort := Prop
def DoubleAdd : SpecSort := ∀ m n : Nat, double (m+n) = double m + double n
attribute [irreducible] SpecSort DoubleAdd
-- Neither local override should change the evidence used in Holey.
attribute [local implicit_reducible] LocalAlias.N
attribute [local irreducible] ImplicitN

-- Check each violation independently. An unrelated failure such as the sorry
-- in oneEqTwo must not let a missing inventory or axiom-use check pass.
run_cmd Command.liftTermElabM do
  let cfg : Config := {
    policyMode := "exact"
    modulePrefixes := #[`Holey]
    unauditedModulePrefixes := #[`Demo]
    principalTheorems := #[`useBad]
    principalTheoremTypes := #[(`useBad, "False")]
    allowedAxioms := #[`propext, `Classical.choice, `Quot.sound, `sorryAx]
  }
  let (_, violations) ← runAudit cfg
  for expected in [
      "oneEqTwo: dependency closure contains sorryAx",
      "mysteryAxiom: axiom declared outside the allowed set",
      "viaAxiom: depends on disallowed axiom(s) [mysteryAxiom]",
      "propext: axiom declared outside the allowed set",
      "useBad: depends on disallowed axiom(s) [propext]",
      "principal theorem useBad: axiom closure exceeds the allowed set",
      "unsafe constants: unexpected [Sneak._unsafe_rec]",
      "implemented_by declarations: unexpected dressed -> replacement",
      "toolchain allowlist: [RulesLean.Assurance.Extra]"] do
    unless violations.any (·.contains expected) do
      throwError "missing violation '{expected}' in {violations}"
  let opaques := #[`dressed, `afterOpaque, `explicitBody, `earlierDefault]
  let partials := #[`barePartial, `realTotal._unsafe_rec,
    `afterOpaque._unsafe_rec, `explicitBody._unsafe_rec, `earlierDefault._unsafe_rec,
    `partialProd, `Aliased.partialProd, `GlobalAlias.partialProd, `LocalAlias.partialProd,
    `boxPartial, `bothDerived, `nestedDerived, `bothFlat, `both,
    `partialId, `mixed, `mixedGlobal, `mixedImplicit, `partialContainers, `partialNonempty,
    `structuralThm._unsafe_rec, `measuredThm._unsafe_rec]
  for (kind, names) in [("opaque constants", opaques), ("partial definitions", partials)] do
    for name in names do
      unless violations.any (fun v => v.startsWith s!"{kind}: unexpected [" && v.contains name.toString) do
        throwError "missing {kind} entry '{name}' in {violations}"
  -- Isolate the two inventories from the deliberate proof and axiom failures.
  let checkInventory := fun (names : Array Name) (expected : Array String) => do
    let (_, errors) ← runAudit { cfg with
      expectedOpaqueConstants := opaques
      expectedPartialDefinitions := names
    }
    let actual := errors.filter fun e =>
      e.startsWith "opaque constants:" || e.startsWith "partial definitions:"
    unless actual == expected do throwError "expected inventory errors {expected}, got {actual}"
  checkInventory partials #[]
  -- LCNF used the companion, but earlierDefault used the global instance where
  -- mkInhabitantFor would have used n. Exact mode requires both declarations.
  checkInventory (partials.erase `earlierDefault._unsafe_rec)
    #["partial definitions: unexpected [earlierDefault._unsafe_rec]"]

  let demo := { cfg with
    modulePrefixes := #[`Demo]
    unauditedModulePrefixes := #[`Holey, `RulesLean.Assurance.Extra]
    expectedPartialDefinitions := #[`churn]
  }
  -- Both elaboration and comparison must see through the aliases.
  let (_, errors) ← runAudit { demo with
    principalTheorems := #[`double_add]
    principalTheoremTypes := #[(`double_add, "DoubleAdd")]
  }
  unless errors.isEmpty do throwError "irreducible expected type: {errors}"

  -- Direct callers bypass both JSON and Bazel analysis.
  let (_, errors) ← runAudit { demo with policyMode := "excat" }
  unless errors.any (·.contains "invalid policy_mode") do throwError "accepted unknown mode: {errors}"
  let native := { demo with
    principalTheorems := #[], principalTheoremTypes := #[]
    expectedNativeTargets := #["//:a", "//:b"]
  }
  let (_, errors) ← runAudit { native with actualNativeTargets := #["//:b", "//:a"] }
  unless errors.isEmpty do throwError "reordered native inventory: {errors}"
  for actual in [#["//:a"], #["//:a", "//:b", "//:c"], #["//:a", "//:a", "//:b"]] do
    let (_, errors) ← runAudit { native with actualNativeTargets := actual }
    unless errors.size == 1 && errors.any (·.contains "native target inventory mismatch") do
      throwError "incorrect native inventory check for {actual}: {errors}"

  -- Direct callers can bypass JSON parsing. Both orderings must diagnose the
  -- duplicate and independently check the specification with the hole.
  let types := #[(`double_add, "∀ (m n : Nat), double (m+n) = double m + double n"), (`double_add, "_")]
  for entries in [types, types.reverse] do
    let (_, errors) ← runAudit { demo with
      principalTheorems := #[`double_add, `«double_add»]
      principalTheoremTypes := entries
    }
    for msg in ["duplicate theorem name 'double_add' in principal_theorems",
        "duplicate theorem name 'double_add' in principal_theorem_types",
        "principal theorem double_add: expected type contains unresolved metavariables: '_'"] do
      unless errors.contains msg do throwError "missing '{msg}' in {errors}"

  for ty in ["_", "∀ (m n : Nat), double (m+n) = _"] do
    let (_, errors) ← runAudit { demo with
      principalTheorems := #[`double_add]
      principalTheoremTypes := #[(`double_add, ty)]
    }
    unless errors == #[s!"principal theorem double_add: expected type contains unresolved metavariables: '{ty}'"] do
      throwError "expected an unresolved metavariable in '{ty}', got {errors}"

  -- The theorem must not supply the missing type of an instance argument.
  let (_, errors) ← runAudit { demo with
    principalTheorems := #[`double_add]
    principalTheoremTypes := #[(`double_add, "∀ (m n : Nat), default = default")]
  }
  unless errors.any (·.contains "principal theorem double_add: expected type does not elaborate") do
    throwError "expected a stuck instance argument, got {errors}"

  -- A generalized universe must stay rigid during comparison. A theorem
  -- restricted to Type 0 cannot satisfy a universe-polymorphic contract.
  let ty := "∀ (T : Type _), T = T"
  let (_, errors) ← runAudit { demo with
    principalTheorems := #[`polyRefl, `monoRefl]
    principalTheoremTypes := #[(`polyRefl, ty), (`monoRefl, ty)]
  }
  unless errors == #[s!"principal theorem monoRefl: type does not definitionally equal expected '{ty}'"] do
    throwError "incorrect universe checking: {errors}"

def main : IO Unit := pure ()
