# perkeep-typh

Companion repo for the `github:typhdotcom/perkeep` fork (see `~/docs/FORKS.md`).
The fork checkout lives as a sibling at `../forks/perkeep` (single `main`
branch, source changes and `README.md` only).

- Build and test local fork edits from here with `nu tasks.nu build` and
  `nu tasks.nu test <pkgs>`, or test the Nix package against local edits with
  `nix build --override-input perkeep-src path:../forks/perkeep`.
- After pushing new commits to `github:typhdotcom/perkeep` `main`, update the
  pin with `nix flake update perkeep-src` and run `nix flake check` and
  `nix build` (updating `vendorHash` in `nix/package.nix` if `go.mod`/`go.sum`
  changed).
- `tasks.nu` points a private Perkeep store at `.perkeep` on `localhost:3179`
  through `CAMLI_CONFIG_DIR`, `CAMLI_VAR_DIR`, and `PERKEEP_CACHE_DIR`.
  `.envrc` points interactive shells here at that private store.
