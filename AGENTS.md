# AGENTS.md

This file gives any coding agent, and human contributors, the instructions for working in this
repository. `CLAUDE.md` imports it, and `.claude/` only links to the rules and skills under
`.agents/`, so make every content change here or there.

## Project overview

`hardened-images` builds hardened Ubuntu server images using
[Packer](https://www.packer.io/) templates. Targets are an
[Azure virtual machine image](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/build-image-with-packer),
a local [QEMU](https://www.qemu.org/) `.qcow2` disk image, and a
vagrant-libvirt `.box` packaged from that `.qcow2` (a former `.ova`
target is documented in git history only). The QEMU target starts from the
official Ubuntu cloud image; Ubuntu 26.04 LTS (Resolute Raccoon) is the default.
Hardening is applied by the external
[konstruktoid/ansible-collection-hardening](https://github.com/konstruktoid/ansible-collection-hardening)
Ansible collection. The collection code is external; it is installed and configured by the Ansible playbook in `config/local.yml`
(with settings from `config/ansible.cfg`). The collection has no umbrella role,
so the playbook's role list is the hardening scope.

## Commands

- `bash build_box.sh` — builds the local `.qcow2` image: generates a
  throwaway SSH keypair, boots the official Ubuntu cloud image in QEMU,
  configures it on first boot from the NoCloud `cidata` seed in
  `seed/user-data.pkrtpl.hcl`, provisions with the `konstruktoid.hardening`
  collection, generates an SBOM (`scripts/sbom.sh`, Syft) and then strips the ephemeral
  keypair (`scripts/cleanup.sh`, always last). Extra args are passed through
  to `packer build`, e.g.
  `bash build_box.sh -var 'ssh_authorized_keys=["ssh-ed25519 ..."]'`. That
  variable is what makes the built image reachable over SSH at all:
  `config/local.yml` sets `sshd_password_authentication: false` and
  `scripts/cleanup.sh` strips the ephemeral keypair, so an image built without
  it is only reachable on the console, with the build password.
  Output (`.qcow2`, `.box`, `.spdx.json`, `.cdx.json`, `CHECKSUMS`) lands under a
  timestamped subdirectory of `output/`. `-except=vagrant` skips the `.box`.
- `packer init -upgrade ubuntu-hardened-azure.pkr.hcl`
  / `packer validate ...` / `packer build ...` — Azure image build. Requires
  Azure credentials; see `azure_vars_export` and `scripts/azure.sh`.
- `shellcheck -x -s bash -f gcc build_box.sh run_qemu.sh azure_vars_export scripts/*.sh tools/*.sh`
  — required to pass; `build_box.sh` runs exactly this list itself.
- `packer fmt -check -diff .` and `packer validate` must both pass for any
  `.pkr.hcl` change. `build_box.sh` runs `packer validate` before `packer build`.
- `pre-commit run --all-files` — `gitleaks`, `shellcheck`, `ansible-lint`,
  `packer fmt`, `detect-private-key`, and the pre-commit-hooks hygiene set.
- `.github/workflows/lint.yml` runs `shellcheck`, `bash -n`, `packer
  fmt`/`validate` and `ansible-lint` in CI, plus `actionlint` and `zizmor` over
  the workflows. `gitleaks`, `detect-private-key` and the hygiene hooks run in
  `pre-commit` only.
- `bash tools/vendor-agent-standards.sh` — re-vendors `instructions/` and
  `.agents/skills/` from the pinned upstream ref, verifying that the ref still
  resolves to the pinned commit before it replaces anything.

## Architecture

- `ubuntu-hardened-qemu.pkr.hcl` / `ubuntu-hardened-azure.pkr.hcl` — Packer
  templates for the two build targets. Provisioning logic is kept out of the
  HCL and lives in `scripts/` and `config/local.yml` instead.
- `config/local.yml` — the playbook that applies the `konstruktoid.hardening`
  roles with this repo's variable overrides (SSH, auditd, etc.). The role list
  maps one-to-one onto the task files the monolithic role ran, in the same
  order, so selecting a role is the hardening switch its `manage_*` variables
  used to be: `aide`, `ufw`, `disable_ipv6` and `disable_wireless` are
  deliberately left out, the old `fstab`, `suid` and `rkhunter` tasks have no
  role in the collection, and `chrony`, `firewalld` and `selinux` had no
  counterpart in the role. `config/ansible.cfg`
  configures the Ansible run. `config/requirements.yml` pins
  `konstruktoid.hardening` itself together with every collection it depends on,
  transitively; both templates upload it and `scripts/hardening.sh` installs
  the whole file with `--no-deps` before reinstalling the collection at
  `var.hardening_collection_version`, so only the listed collection
  versions are installed unless that variable is overridden. The pins are Git tags, which upstream can move, not
  commit hashes. `ansible-core` itself is not pinned.
  `.github/workflows/lint.yml` hands the same file to the `ansible-lint` action
  as `requirements_file`, which is what makes the collection's roles resolvable
  during lint. Keep it in sync when bumping the collection version.
- `seed/user-data.pkrtpl.hcl` (+ `seed/meta-data`) — cloud-init NoCloud seed,
  attached to the build VM as a `cidata` CD-ROM via `cd_content`. It sets the
  build user's password hash with `hashed_passwd`, because cloud-init ignores
  `passwd` for the `ubuntu` account the cloud image already ships. The finished
  image deliberately keeps cloud-init and Ubuntu's `default_user`, so deployment
  user data without a `users` list grants `ubuntu` passwordless `sudo`;
  `README.md` documents this under "Deploying with cloud-init".
- `scripts/upgrade.sh` — upgrades all packages and reboots; must run first, before
  the file uploads, because the reboot empties `/tmp`. `scripts/cleanup.sh` purges
  every kernel except the running one, so without the reboot it removes the
  upgraded kernel together with the metapackage that tracks kernel updates.
- `scripts/hardening.sh` — waits for cloud-init to settle, then invokes the
  Ansible provisioning step.
  `scripts/cleanup.sh` — strips the ephemeral Packer SSH keypair and resets
  cloud-init's seed and instance state before the build finishes; must always
  run, and must run last. `scripts/sbom.sh` —
  generates SPDX/CycloneDX SBOMs with Syft, downloading and checksum-verifying
  the pinned release rather than piping an installer into a shell. Both
  templates run it, and because `scripts/cleanup.sh` has to stay last, the SBOM
  is a pre-cleanup snapshot: it still lists packages and files that cleanup
  subsequently purges from the shipped image. Both templates also declare
  `scripts/cleanup.sh` as an `error-cleanup-provisioner`, so a failing
  provisioner still strips the keypair when the build runs with
  `-on-error=run-cleanup-provisioner`. `scripts/azure.sh` — Azure-specific
  provisioning helper.
- The scripts take their pinned versions and the build username from
  `environment_vars` set by the templates (`HARDENING_COLLECTION_VERSION`,
  `SYFT_VERSION`, `BUILD_USERNAME`), each with a matching default so the script
  still runs standalone. Change the version in the template variable, not in
  the script. The sudo password travels the same way, as `SUDO_PASSWORD` in
  the provisioner environment file (`use_env_var_file = true`); never
  interpolate `var.password` into `execute_command` or `shutdown_command`, and
  keep it out of `--preserve-env` so sudo drops it before the script runs.
  The QEMU template therefore sets `POWEROFF_AFTER_CLEANUP=true`, which makes
  `scripts/cleanup.sh` arm the poweroff itself while it still has root, and its
  `shutdown_command` is a bare `true` that only makes Packer wait for the
  machine to go down. The Azure builder deprovisions on its own and must not
  get that variable.
- `vagrant/Vagrantfile` — packaged into the `.box` by the QEMU template's
  `vagrant` post-processor (libvirt provider). The box is the hardened image
  unchanged: no `vagrant` user, no insecure key, password-protected sudo. Keep it
  that way; the Vagrantfile adapts Vagrant to the image (SSH as the build user,
  `insert_key = false`, no default synced folder, no fstab edit, OVMF loader and NVRAM), never
  the reverse.
- `tools/vendor-agent-standards.sh` — repository tooling, not provisioning.
  Nothing under `tools/` is uploaded into an image.
- `build_box.sh` — orchestrates the full local QEMU build lifecycle
  (keypair generation, `packer build`, cleanup, SBOM, checksums).
- `run_qemu.sh` — boots a built image for inspection. It passes `-snapshot`, so
  guest writes are discarded and the `.qcow2` keeps matching its `CHECKSUMS`
  entry; without it, booting an image invalidates the recorded checksum.
- `azure_vars_export` — creates/resets the Azure service principal, exports
  `ARM_*` credentials into the current shell, and detects the caller's public
  IP so the build VM's NSG only allows inbound SSH from that address. Never
  persist these credentials to disk.
- `.github/workflows/lint.yml` — `packer fmt`/`validate`, `shellcheck`,
  `actionlint`, `zizmor` and `ansible-lint`. `slsa.yml` — checksums the build
  definition, not the images, and generates SLSA provenance for it on push, tag
  and release.
  `dependency-review.yml`, `scorecards.yml`, `issues.yml` are supporting
  supply-chain/repo-hygiene workflows.

## Security and quality rules

Read the path-scoped rules as well before changing the paths they cover:

- [`.agents/instructions/ansible.md`](.agents/instructions/ansible.md): `config/` and cloud-init
  templates.
- [`.agents/instructions/packer-shell.md`](.agents/instructions/packer-shell.md): `*.pkr.hcl` and
  every shell script.
- [`.agents/instructions/github-actions.md`](.agents/instructions/github-actions.md):
  `.github/workflows/` and any action definition.

For every change:

- Do not remove, weaken, or silently broaden hardening. Relaxing a setting such as
  `sshd_password_authentication`, dropping a role from `config/local.yml`, or disabling audit rules
  needs an explicit request and a documented rationale.
- Treat SSH access, the `ubuntu` account and password, sudo, PAM, audit/logging, firewall, mounts,
  sysctl, services, and authentication, all set through `config/local.yml`, as high-sensitivity.
- Bias recommendations toward CIS Benchmarks, DISA STIG guidance, and CMMC-oriented practices. Prefer
  restrictive defaults and least functionality, and keep access control, logging, and enforcement
  explicit in `config/local.yml`.
- Never hardcode secrets, and never persist Azure `ARM_*` credentials, SSH keys, or passwords to disk,
  the repository, or the image. `scripts/cleanup.sh` must always strip the ephemeral provisioning
  keypair.
- Keep the build reproducible. Do not introduce hidden network fetches, unpinned tooling, or
  curl-pipe-to-shell, and pin the hardening collection to a tag, not a branch.
- Keep Packer templates declarative, with provisioning logic in `scripts/` or `config/local.yml`.
- Shell scripts use `set -euo pipefail`, or equivalent explicit error handling, and pass `shellcheck`.
- Ansible stays module-first, idempotent, and FQCN, with explicit `owner`, `group`, and quoted octal
  `mode` on managed files. Double-quote YAML strings in `config/local.yml` and workflows.
- Leave no broad network exposure, permissive firewall rule, or world-writable mode in the image.
- Do not skip SBOM, checksum, or provenance steps. A good local build leaves a bootable `.qcow2`, a
  `.box`, SBOMs, and checksums under `output/`.
- Prefer minimal, reversible diffs, and maintainability over clever one-liners. Fix lint and validation
  failures; suppressing one is a last resort and needs a justification.
- For a sensitive change, explain the rationale, operational impact, and compatibility tradeoffs. Flag
  high-impact changes to remote access, boot behavior, authentication, or audit posture.

In a review, prioritize security misconfiguration in `config/local.yml`, credential exposure, unpinned
or unverified dependencies, file ownership/mode and idempotency, and exposure in network, service, or
authentication paths. For each meaningful finding give: Finding, Risk (Critical/High/Medium/Low),
Location, Recommendation, and a safer example as a short code snippet.

## Agent skills and instructions

Skills live in `.agents/skills/`, with `.claude/skills/<name>` symlinked to
each so Claude Code still discovers them. Both these and `instructions/` are
vendored from
[konstruktoid/agent-instructions-skills](https://github.com/konstruktoid/agent-instructions-skills)
and carry the upstream ref and commit in a header comment. Never edit them
locally: bump `DEFAULT_UPSTREAM_REF` and `DEFAULT_UPSTREAM_COMMIT` in
`tools/vendor-agent-standards.sh` and re-run it.
The script also rewrites upstream-only paths (`skills/<category>/<name>/` and
`${CLAUDE_PLUGIN_ROOT}/instructions/`) to this repository's layout, and links
references to upstream files that are not vendored here to the pinned commit.

- `bash-secure-scripting` / `bash-testing` — extend the shellcheck/strict-mode
  baseline in `instructions/bash_coding_instructions.md`, which is the source
  of truth for it. Consult them before changing `build_box.sh`, `run_qemu.sh`,
  `azure_vars_export`, or anything under `scripts/`. They complement
  `.agents/instructions/packer-shell.md`, which stays
  authoritative for Packer template and SBOM/provenance concerns.
- `github-actions-security` — applies to `.github/workflows/**`, alongside
  `.agents/instructions/github-actions.md`.
- `github-repository-security` — applies to repository-level configuration:
  rulesets, scanning, `SECURITY.md`, `CODEOWNERS`, release and tag protection.
- `github-organization-governance` — applies to settings that span repositories:
  organization and enterprise policy, org-wide rulesets, member, team, app and
  token access. Referenced by `instructions/github_governance_instructions.md`.
- `ansible-verification-loop` — applies to `config/*.yml`, alongside
  `.agents/instructions/ansible.md`.
