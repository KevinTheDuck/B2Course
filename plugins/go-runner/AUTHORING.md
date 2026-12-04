# Authoring guide — Go book

- Code fences use `go`. Keep listings exactly as printed (gofmt tabs are fine).
- Labs: every exercise is a Go module. `starter/` and `solution/` each contain `go.mod` (module `exercise`) and the
  package files; `tests/` holds `*_test.go` files in the same package. The starter must compile and fail at least one
  test; the solution must pass all of them.
- Use only the standard library (no network during tests).
- Put function signatures the tests rely on in the starter with a `// TODO` body that returns zero values.
- `:::check` code snippets use `language: "go"`.
