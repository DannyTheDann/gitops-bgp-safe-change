.PHONY: check lab drill clean

ifeq ($(OS),Windows_NT)
PYTHON := python
else
SHELL := /usr/bin/env bash
.SHELLFLAGS := -euo pipefail -c
PYTHON := python3
endif

check:
	$(PYTHON) -c "import glob,json,os,shutil,subprocess,sys; \
	user_path=''; \
	exec('try:\n import winreg\n with winreg.OpenKey(winreg.HKEY_CURRENT_USER, \"Environment\") as k:\n  user_path=winreg.QueryValueEx(k, \"Path\")[0]\nexcept Exception:\n pass'); \
	os.environ['PATH']=(user_path+os.pathsep if user_path else '')+os.environ.get('PATH',''); \
	sh_files=sorted([os.path.join(r,f) for r,_,fs in os.walk('.') if '.git' not in r.split(os.sep) for f in fs if f.endswith('.sh')]); \
	yml_files=sorted([os.path.join(r,f) for r,_,fs in os.walk('.') if '.git' not in r.split(os.sep) for f in fs if f.endswith(('.yml','.yaml'))]); \
	lf_exts=('.sh','.conf','.service','.yml','.yaml','.json','.nft','.tmpl'); \
	lf_targets=[p for r,_,fs in os.walk('.') if '.git' not in r.split(os.sep) for f in fs for p in [os.path.join(r,f)] if f=='Makefile' or f.endswith(lf_exts)]; \
	lf_targets.append(os.path.join('.git','hooks','commit-msg')); \
	crlf=[p for p in lf_targets if os.path.isfile(p) and b'\r\n' in open(p,'rb').read()]; \
	assert not crlf, f'CRLF detected in: {crlf}'; \
	print(f'LF check passed ({len(lf_targets)} files)'); \
	sc=shutil.which('shellcheck'); assert sc, 'shellcheck not found'; \
	sf=shutil.which('shfmt'); assert sf, 'shfmt not found'; \
	yl=shutil.which('yamllint'); assert yl, 'yamllint not found'; \
	subprocess.run([sc,'-S','warning',*sh_files],check=True); \
	subprocess.run([sf,'-d','-i','2',*sh_files],check=True); \
	subprocess.run([yl,'-d','relaxed',*yml_files],check=True); \
	d=json.load(open('configs/routinator/slurm.json',encoding='utf-8')); \
	assert d.get('slurmVersion')==1 and len(d.get('locallyAddedAssertions',{}).get('prefixAssertions',[]))==2; \
	print(f'Static linters ({len(sh_files)} .sh, {len(yml_files)} .yml) and slurm.json check passed')"
ifeq ($(OS),Windows_NT)
	@$(PYTHON) -c "print('Note: bird -p, nft -c -f, and ip netns drills are pending Ubuntu 24.04 execution')"
else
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
endif

lab:
ifeq ($(OS),Windows_NT)
	@echo "lab target requires Ubuntu 24.04 Linux host" && exit 1
else
	@if [ -z "$(NODE)" ]; then \
		echo "Usage: sudo make lab NODE=<vps1-hub|vps2-edge-a|vps3-edge-b>"; \
		exit 2; \
	fi
	bash baseline/setup-memory-guard.sh
	bash scripts/install-bgp-rpki.sh --node "$(NODE)"
endif

drill:
ifeq ($(OS),Windows_NT)
	@echo "ip netns drills require Ubuntu 24.04 Linux; run in CI or Ubuntu VM" && exit 1
else
	bash drills/01-safe-rollback.sh
	bash drills/02-rpki-origin-hijack.sh
	bash drills/03-rpki-subprefix-hijack.sh
	bash drills/04-graceful-drain-wg-isolation.sh
endif

clean:
	$(PYTHON) -c "import glob,os; \
	[os.remove(p) for pat in ('*.log','*.pid','*.bak','*.tmp','evidence/*.tmp') for p in glob.glob(pat) if os.path.isfile(p)]"
