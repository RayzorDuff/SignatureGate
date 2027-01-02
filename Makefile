.PHONY: version validate release-check prepare-release rotate-migrations

version:
	@cat VERSION

validate:
	@python3 scripts/check_repository_naming.py
	@python3 scripts/validate_release.py --assets

# Publication is shared tooling in RootedOps: preview by default, APPLY=1 PLAN=<sha256> publishes.
ROOTEDOPS ?= ../RootedOps
.PHONY: release
release:
	@$(MAKE) --no-print-directory -C $(ROOTEDOPS) release REPO_DIR="$(CURDIR)" STATUS="$(abspath $(STATUS))" \
		COMMIT="$(COMMIT)" ASSETS="$(abspath $(ASSETS))" APPLY="$(APPLY)" PLAN="$(PLAN)"

release-check: validate
	@python3 scripts/upgrade_database.py --check
	@python3 scripts/validate_release.py

prepare-release:
	@if [ -z "$(VERSION)" ]; then echo "Usage: make prepare-release VERSION=x.y.z [RELEASE_DATE=YYYY-MM-DD]"; exit 1; fi
	@python3 scripts/prepare_release.py --version "$(VERSION)" $(if $(RELEASE_DATE),--release-date "$(RELEASE_DATE)",)

# Operator-triggered, only after the release tag has been published.
rotate-migrations:
	@python3 scripts/upgrade_database.py --rotate
