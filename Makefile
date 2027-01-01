# Convenience targets for the spupuz profile repository

.PHONY: validate check
validate:
	bash ./validate-assets.sh

# Read-only CI check: never auto-fix assets or probe external links.
check:
	VALIDATE_NO_FIX=1 SKIP_LINK_CHECK=1 bash ./validate-assets.sh
