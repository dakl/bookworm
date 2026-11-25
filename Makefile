.PHONY: test test-app test-engine lint lint-app lint-engine format metrics

RUFF = uvx ruff@0.15.0
# Warnings are errors, and data-race checks are on, without Swift 6's run-time checks.
SWIFT_FLAGS = -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors

test: test-app test-engine

test-app:
	cd app && swift build --build-tests $(SWIFT_FLAGS)
	cd app && swift test --skip-build $(SWIFT_FLAGS)

# Only the tests that need no voice model; they skip themselves when CI is set.
# Run the others with: cd engine && uv run test_pocket.py
test-engine:
	cd engine && CI=1 uv run --no-project --python 3.12 --with "numpy>=2,<3" python -m unittest -v

lint: lint-app lint-engine

lint-app:
	cd app && swift format lint --strict --recursive Sources Tests Package.swift

lint-engine:
	cd engine && $(RUFF) check
	cd engine && $(RUFF) format --check
	cd engine && uv lock --check

format:
	cd app && swift format format --in-place --recursive Sources Tests Package.swift
	cd engine && $(RUFF) check --fix
	cd engine && $(RUFF) format

# Counts, not targets: tools/metrics.py says why, and CI reports them on every PR. Needs node.
metrics:
	uv run --script tools/metrics.py --out metrics.json
