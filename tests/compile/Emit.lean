import Lean
import Legacy
import Modules.Leaf

run_cmd do
  let some dir ← IO.getEnv "EMIT_DIR" | throwError "missing output directory"
  let some input ← IO.getEnv "PAYLOAD" | throwError "missing payload"
  IO.FS.writeFile (System.FilePath.mk dir / "answer.txt") (toString (legacyValue + leafValue))
  IO.FS.writeFile (System.FilePath.mk dir / "copy.txt") (← IO.FS.readFile input)
