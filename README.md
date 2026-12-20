# perkeep-typh

Nix packaging, NixOS module, development shell, and operational tasks for the
[typhdotcom/perkeep](https://github.com/typhdotcom/perkeep) fork.

## Outputs

- `packages.default`: `perkeepd`, `pk`, `pk-get`, `pk-put`, `pk-mount` built
  from the pinned `perkeep-src` input (`github:typhdotcom/perkeep`), plus
  `perkeep-local` for running a self-contained store against a state directory
  without hardcoding ports or requiring a system service.
- `packages.perkeep`, `packages.perkeep-local`: the Go binaries and the local
  store wrapper individually.
- `nixosModules.default`: configures `services.perkeep` (`perkeepd` user service
  in `$XDG_STATE_HOME/perkeep`, session variables for the `pk` tools, additional
  named `instances`, and `pk-mount` services via `mounts`).
- `devShells.default`: Go, `gopls`, `fuse3`, and Nushell for working on the fork.

## Self-contained stores (`perkeep-local`)

```nu
# Ephemeral server on a free loopback port (reuses a live store if client-config.json answers)
perkeep-local --state .perkeep -- pk-put permanode -title example

# Persistent foreground server for interactive work
perkeep-local --state .perkeep
```

## Tasks

Run against the sibling fork checkout (`../forks/perkeep`, `../perkeep`, or
`$env.PERKEEP_SRC`):

```nu
nu tasks.nu build           # build perkeepd and pk tools into .perkeep/bin
nu tasks.nu test ./pkg/...  # run go test in the fork checkout
nu tasks.nu serve           # build and run private perkeepd on localhost:3179
nu tasks.nu collect         # garbage-collect a store in place
nu tasks.nu check           # nix flake check
```

To build the Nix package from a local fork checkout instead of the locked GitHub
revision:

```nu
nix build --override-input perkeep-src path:../forks/perkeep
```

[Apache License 2.0](LICENSE)
