/-- A small Lean 4 library used by the basic example. -/

def hello : String := "Hello from rules_lean"

def greet (name : String) : String := s!"Hello, {name}!"
