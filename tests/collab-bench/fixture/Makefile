.PHONY: hooks verify verify-full risk review

hooks:
	git config core.hooksPath .githooks

verify:
	@python3 -m unittest discover -s tests

verify-full: verify

risk:
	@scripts/workflow/risk.sh

review:
	@scripts/workflow/review.sh
