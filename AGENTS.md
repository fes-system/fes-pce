# Working in fes-pce

Follow the [shared FES rules](https://github.com/fes-system/fes/blob/main/AGENTS.md#pr-workflow-lanes-merge-gate-review-stacks-hil-ops)
for lanes, review, stacks and merge authority. This is the DE25 packaging branch. Target `fes` for packaging changes and
`main` for portable changes. Bring upstream changes into `fes` by merge.
Never rebase, force-push or amend a pushed commit.

## Handoff and checks

Finish the `@codex review` cycle before handing a PR to Lander. Mark it ready,
add `lane:lander` and comment with the tests and remaining work. Use
`lane:deano` for Deano's own work.

Both jobs of `PC Engine CI` must pass on the reviewed head. Run
`make -C cores/fes-pce test synth` and the [DE25 adapter tests](boards/de25nano/pce/README.md).
Report any additional FPGA builds separately. Kit HIL belongs at the
distribution pin. This development family has no package or pin yet.

## Source boundaries

Keep `cores/fes-pce` independently buildable. The port producer reads `PCE.sv`, `files.qip`, `rtl/pll*` and `fes/` at the
root. The adapter tests live in `boards/de25nano/pce`. Keep the GPL-2.0-or-later grant explicit on every
new source file. Do not copy console logic with unclear provenance or
commit games, firmware, System Cards, discs or third-party test vectors.
