<!-- SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools> -->
<!-- SPDX-License-Identifier: MIT -->

# Developing this package

Back to the [README](../../README.md).

## Development environment

`devenv.nix` holds the toolchain CI uses: OTP 27, Elixir 1.20, PostgreSQL 16
and `xmllint`. `devenv shell` gives it to you locally. The same file builds
the dev container image that `.devcontainer/devcontainer.json` uses:

```sh
devenv container build devenv
devenv container copy devenv --registry docker-daemon:   # load into Docker
devenv container copy devenv                              # push to the registry in devenv.nix
```

In the dev container, `postStartCommand` starts PostgreSQL on
`localhost:5432`, so `mix test` runs the whole suite. `postCreateCommand`
adds a staged platform CA (`.sdlc-ca-bundle.crt`) to the trust store without
`sudo`; see `.devcontainer/install-ca.sh`. When you change `devenv.nix` or
`devenv.lock`, bump `containers.devenv.version` and the image tag in
`devcontainer.json` together.

## Checks before a push, and in CI

Run `bin/install-hooks` once per clone. Git then runs `.githooks/pre-push`
before every push: it runs `scripts/pre-ci --only push`, the static checks CI
runs (compile with warnings as errors in test and dev, format, Credo, unused
dependencies and the Iron Laws judge), inside the devenv shell when devenv is
installed.

Pull requests run `.github/workflows/lean.yml`: those static checks from the
same script, and the tests. Its `gate` job is the required check. Pushes to
master, tags and a weekly run also run dialyzer, the docs, both dependency
audits and REUSE (`elixir.yml`), skip a tree a green run already tested, and
keep one issue open while that run is red.
