SHELL := /bin/sh
PWSH ?= pwsh
PORT ?= 8080

.PHONY: run test http-test check clean

run:
	PORT=$(PORT) PUBLIC_DIR="$(CURDIR)/public" \
	  $(PWSH) -NoLogo -NoProfile -File src/server.ps1

test:
	$(PWSH) -NoLogo -NoProfile -File tests/model.Tests.ps1
	$(PWSH) -NoLogo -NoProfile -Command '$$errors = @(); Get-ChildItem src,tests -Include *.ps1,*.psm1 -Recurse | ForEach-Object { $$null = [System.Management.Automation.Language.Parser]::ParseFile($$_.FullName, [ref]$$null, [ref]$$errors) }; if ($$errors.Count) { $$errors | Format-List; exit 1 }'
	node --check public/app.js

http-test:
	./tests/http-test.sh

check: test http-test

clean:
	rm -rf build
