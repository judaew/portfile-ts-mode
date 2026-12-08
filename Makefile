PORTFILE_LANGUAGE_URL := https://raw.githubusercontent.com/judaew/tree-sitter-portfile/main/extra/portfile-language.json

.PHONY: update test

update:
	curl --fail --silent --show-error --location \
		--output portfile-language.json \
		$(PORTFILE_LANGUAGE_URL)

test:
	emacs --batch -Q -L . -l portfile-ts-mode-tests.el \
		-f ert-run-tests-batch-and-exit
