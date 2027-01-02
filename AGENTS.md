# Repository instructions

Read [STYLE.md](STYLE.md) before changing code or documentation. Every PR must follow its source-contract, brevity and documentation rules.

For substantial design work, start by writing the smallest application that would use the proposed interface. Where composition matters, show how the caller uses the result. Make the example executable early and vary one condition that should change the observable outcome. Keep the decision under test in the implementation. When review exposes a design principle, apply it across the diff.

Run the checks in [docs/source-quality.md](docs/source-quality.md), plus tests appropriate to the change. Complete contracts for changed declarations; use the CI audit to find remaining migration work. Keep agent working notes in `yap/`, outside `docs/`. Do not claim the whole tree is documented while the audit reports gaps.

Use the evidence labels in [docs/formal-contracts.md](docs/formal-contracts.md). A simulation is a witness; bounded formal checks must state their horizon. Proof claims must identify the property, quantified domain, assumptions and trust boundary.
