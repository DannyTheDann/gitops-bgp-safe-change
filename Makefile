.PHONY: check lab drill clean

SHELL := /usr/bin/env bash
.SHELLFLAGS := -euo pipefail -c

check:
	@python3 - <<'PY'
	import json, os, sys
	exts = (".sh", ".conf", ".service", ".yml", ".yaml", ".json", ".nft", ".tmpl")
	targets = [
		os.path.join(r, f)
		for r, _, fs in os.walk(".")
		if ".git" not in r.split(os.sep)
		for f in fs
		if f == "Makefile" or f.endswith(exts)
	]
	crlf = [p for p in sorted(targets) if b"\r\n" in open(p, "rb").read()]
	assert not crlf, f"CRLF detected in: {crlf}"
	print(f"LF check passed ({len(targets)} files)")
	d = json.load(open("configs/routinator/slurm.json", encoding="utf-8"))
	assert d.get("slurmVersion") == 1
	assert len(d.get("locallyAddedAssertions", {}).get("prefixAssertions", [])) == 2
	print("slurm.json check passed")
	PY
	find . -path ./.git -prune -o -type f -name '*.sh' -print0 | xargs -0 shellcheck -S warning
	find . -path ./.git -prune -o -type f -name '*.sh' -print0 | xargs -0 shfmt -d -i 2
	find . -path ./.git -prune -o -type f \( -name '*.yml' -o -name '*.yaml' \) -print0 | xargs -0 yamllint -d relaxed
	@if command -v bird >/dev/null 2>&1; then \
		if [ "$$EUID" -eq 0 ]; then \
			install -d -o bird -g bird -m 0750 /var/log/bird; \
			[ -e /var/log/bird/bird.log ] || install -o bird -g bird -m 0640 /dev/null /var/log/bird/bird.log; \
			for cfg in configs/bird/*.conf; do bird -p -c "$$cfg"; done; \
		elif sudo -n true 2>/dev/null; then \
			sudo install -d -o bird -g bird -m 0750 /var/log/bird; \
			[ -e /var/log/bird/bird.log ] || sudo install -o bird -g bird -m 0640 /dev/null /var/log/bird/bird.log; \
			for cfg in configs/bird/*.conf; do sudo bird -p -c "$$cfg"; done; \
		else \
			echo "Skipping bird -p (requires root/sudo for /var/log/bird)"; \
		fi; \
	else \
		echo "Pending Ubuntu 24.04: bird not installed"; \
	fi
	@if command -v nft >/dev/null 2>&1; then \
		if [ "$$EUID" -eq 0 ]; then \
			for ruleset in configs/nftables/*.nft; do nft -c -f "$$ruleset"; done; \
		elif sudo -n true 2>/dev/null; then \
			for ruleset in configs/nftables/*.nft; do sudo nft -c -f "$$ruleset"; done; \
		else \
			echo "Skipping nft -c -f (requires root/sudo)"; \
		fi; \
	else \
		echo "Pending Ubuntu 24.04: nftables not installed"; \
	fi

lab:
	@if [ -z "$(NODE)" ]; then \
		echo "Usage: sudo make lab NODE=<vps1-hub|vps2-edge-a|vps3-edge-b>"; \
		exit 2; \
	fi
	bash baseline/setup-memory-guard.sh
	bash scripts/install-bgp-rpki.sh --node "$(NODE)"

drill:
	bash drills/01-safe-rollback.sh
	bash drills/02-rpki-origin-hijack.sh
	bash drills/03-rpki-subprefix-hijack.sh
	bash drills/04-graceful-drain-wg-isolation.sh

clean:
	find . -path '*/.git' -prune -o -type f \( -name '*.log' -o -name '*.pid' -o -name '*.bak' -o -name '*.tmp' \) -delete
