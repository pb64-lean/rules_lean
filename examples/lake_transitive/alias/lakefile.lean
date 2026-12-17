import Lake
open Lake DSL

package alias_fixture

-- Same locked package as the transitive example, under a single dotted name.
require «foo.bar» from git
  "https://github.com/Lean-zh/binary.git" @ "c1adb7380ea3a538cd800bc5974a1fa05d8b488e"
